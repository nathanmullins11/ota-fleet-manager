#!/usr/bin/env bash
# Scale measurements (issue #52): staged rollout and automatic rollback at 10, 25 and 50
# devices, with the real health settings. Devices always run on this machine; the control
# plane runs here too, or on the cloud VM with --cloud.
#
#   tools/measure.sh                       # 10, 25 and 50 devices, 3 runs each (about 1 hour)
#   tools/measure.sh --sizes 10 --runs 1   # quick check (about 7 minutes)
#   tools/measure.sh --cloud <vm-ip> --ssh-key <key.pem>
#                                          # control plane on the VM, reached over SSH
#   tools/measure.sh --stages 1,3,6        # another stage plan (default 10%,50%,100%)
#   tools/measure.sh --no-compare          # skip the all-at-once rollout of 2.1
#   tools/measure.sh --out DIR             # where to write results (default docs/measurements/...)
#   tools/measure.sh --keep                # leave the last control plane and devices running
#
# Each run starts N fresh devices on firmware 1.0, then:
#   1. rolls out 2.0 to every device in stages (healthy: every stage must pass)
#   2. rolls out faulty 2.1 the same way (should halt in stage 1 and roll back)
#   3. rolls out 2.1 to every device at once, for comparison (halts and rolls back everyone)
# and reads the timings and resource use from the database. Each fleet size gets a fresh
# control plane and database. Results: runs.csv and control_plane.csv (one row per run, and
# per run and service), decisions.csv (every rollout decision), environment.txt, and
# results.md (mean and range per size, from tools/measure_report.py).
#
# --cloud: the VM must run this repository's control plane in ~/ota-fleet-manager (set up
# by demo/cloud/control-plane.sh), on the same commit as here. Its database is wiped for
# each fleet size. Devices need demo/cloud/ca.crt and demo/cloud/device.env from the VM:
#   scp -i <key.pem> ubuntu@<vm-ip>:ota-fleet-manager/deploy/mqtt/generated/{ca.crt,device.env} demo/cloud/
set -uo pipefail

SIZES="10 25 50"
RUNS=3
OUT=""
KEEP=0
STAGES="10%,50%,100%"
COMPARE=1
CLOUD=""
SSH_KEY=""
SSH_USER=ubuntu
while (($#)); do
    case "$1" in
        --sizes) SIZES=${2:-}; shift ;;
        --runs) RUNS=${2:-}; shift ;;
        --out) OUT=${2:-}; shift ;;
        --keep) KEEP=1 ;;
        --stages) STAGES=${2:-}; shift ;;
        --no-compare) COMPARE=0 ;;
        --cloud) CLOUD=${2:-}; shift ;;
        --ssh-key) SSH_KEY=${2:-}; shift ;;
        --ssh-user) SSH_USER=${2:-}; shift ;;
        -h|--help) sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
    esac
    shift
done
SIZES=${SIZES//,/ }
for n in $SIZES; do
    if ! [[ "$n" =~ ^[0-9]+$ ]] || ((n < 1 || n > 50)); then echo "--sizes: numbers from 1 to 50" >&2; exit 2; fi
done
if ! [[ "$RUNS" =~ ^[0-9]+$ ]] || ((RUNS < 1)); then echo "--runs: a number of 1 or more" >&2; exit 2; fi
[[ -n "$STAGES" ]] || { echo "--stages: a plan such as 1,3,6 or 10%,50%,100%" >&2; exit 2; }
if [[ -n "$SSH_KEY" && ! -r "$SSH_KEY" ]]; then echo "--ssh-key: cannot read $SSH_KEY" >&2; exit 2; fi

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export AUTO=1
# The real settings, not the demo's shortened ones: these are what the requirements mean.
export HEALTH_WINDOW_SECONDS=60
export OTA_OPERATOR=measure

if [[ -n "$CLOUD" ]]; then
    MODE=cloud
    export CP_LOCAL=0 CP_PROJECT=""
    export MQTT_HOST=$CLOUD
    export REGISTRY_URL=http://$CLOUD:8080
    export CA_CERT="$REPO_DIR/demo/cloud/ca.crt"
    if [[ ! -f "$CA_CERT" || ! -f "$REPO_DIR/demo/cloud/device.env" ]]; then
        echo "Missing demo/cloud/ca.crt or demo/cloud/device.env. Copy them from the VM:" >&2
        echo "  scp ${SSH_KEY:+-i $SSH_KEY }$SSH_USER@$CLOUD:ota-fleet-manager/deploy/mqtt/generated/{ca.crt,device.env} demo/cloud/" >&2
        exit 2
    fi
    set -a
    # shellcheck source=/dev/null
    source "$REPO_DIR/demo/cloud/device.env"
    set +a
else
    MODE=local
    export CP_LOCAL=1
    export CP_PROJECT=ota-measure
    export MQTT_HOST=host.docker.internal
    export REGISTRY_URL=http://host.docker.internal:8080
    export POSTGRES_PASSWORD="measure-$RANDOM$RANDOM"
    export GRAFANA_ADMIN_PASSWORD="measure-$RANDOM$RANDOM"
    export GRAFANA_DB_PASSWORD="measure-$RANDOM$RANDOM"
    export MQTT_ORCHESTRATOR_PASSWORD="measure-$RANDOM$RANDOM"
    export MQTT_OPS_PASSWORD="measure-$RANDOM$RANDOM"
    export DEVICE_SECRET="measure-$RANDOM$RANDOM$RANDOM"
    export MQTT_SECURITY_DIR="$REPO_DIR/demo/.generated"
    export CA_CERT="$MQTT_SECURITY_DIR/ca.crt"
fi

# shellcheck source=demo/lib/common.sh
source "$REPO_DIR/demo/lib/common.sh"

if [[ "$MODE" == cloud ]]; then
    # One SSH connection, reused for every command (the script runs a query every second).
    SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=30
              -o ControlMaster=auto -o ControlPath="/tmp/ota-measure-ssh-%C" -o ControlPersist=120)
    [[ -n "$SSH_KEY" ]] && SSH_OPTS+=(-i "$SSH_KEY")
    remote() { ssh "${SSH_OPTS[@]}" "$SSH_USER@$CLOUD" "$@"; }
    # Replaces common.sh's cp_compose, so cp_psql and cli run on the VM. HEALTH_WINDOW_SECONDS
    # in the environment wins over the VM's deploy/.env (which may set the demo's 20 s).
    cp_compose() {
        remote "cd ~/ota-fleet-manager/deploy && HEALTH_WINDOW_SECONDS=$HEALTH_WINDOW_SECONDS docker compose $(printf '%q ' "$@")"
    }
fi

OUT=${OUT:-$REPO_DIR/docs/measurements/$MODE-$(date +%Y%m%d-%H%M)}
mkdir -p "$OUT"
RUNS_CSV="$OUT/runs.csv"
CP_CSV="$OUT/control_plane.csv"
DECISIONS_CSV="$OUT/decisions.csv"
LOG="$OUT/measure.log"
RUN_COLUMNS="size,run,canary_devices,healthy_state,healthy_total_s,stage1_s,stage2_s,stage3_s,\
faulty_state,faulty_devices_updated,faulty_devices_skipped,fault_detect_s,rollback_s,\
fault_to_rollback_s,update_to_halt_s,device_cpu_avg,device_cpu_max,device_mem_avg_mib,\
device_mem_max_mib,cp_cpu_avg,cp_mem_avg_mib,halt_reason,\
all_at_once_state,all_at_once_devices_updated,all_at_once_fault_to_rollback_s,all_at_once_update_to_halt_s"
[[ -s "$RUNS_CSV" ]] || echo "$RUN_COLUMNS" >"$RUNS_CSV"
[[ -s "$CP_CSV" ]] || echo "size,run,service,cpu_avg,cpu_max,mem_avg_mib,mem_max_mib" >"$CP_CSV"
[[ -s "$DECISIONS_CSV" ]] || echo "size,run,rollout_id,target_version,event,stage,created_at,actor,reason" >"$DECISIONS_CSV"
exec > >(tee -a "$LOG") 2>&1

cleanup() {
    echo
    if [[ "$KEEP" == 1 ]]; then
        info "Left running (--keep). Remove the devices later with:"
        info "  docker rm -f \$(docker ps -aq --filter label=$DEMO_LABEL)"
        [[ "$MODE" == local ]] && \
            info "  POSTGRES_PASSWORD=unused docker compose -p $CP_PROJECT -f deploy/docker-compose.yml down -v"
        return
    fi
    if [[ "$MODE" == cloud ]]; then
        info "Removing the devices (the control plane on the VM keeps running, with the last results)..."
        remove_devices
        ssh "${SSH_OPTS[@]}" -O exit "$SSH_USER@$CLOUD" >/dev/null 2>&1
        return
    fi
    info "Cleaning up: removing the devices and the measurement control plane..."
    remove_devices
    cp_compose down -v --remove-orphans >/dev/null 2>&1
}

require_docker
check_no_other_devices
if [[ "$MODE" == cloud ]]; then
    remote true || die "Cannot sign in to $SSH_USER@$CLOUD over SSH. Check --ssh-key, the user, and that the security group allows port 22 from your IP."
    port_open "$CLOUD" 8883 || die "The broker at $CLOUD:8883 is not reachable. Is the control plane running, and does the security group allow 8883 from your IP?"
    port_open "$CLOUD" 8080 || die "The software registry at $CLOUD:8080 is not reachable (security group: allow 8080 from your IP)."
    # The control plane's code is deploy/ (and firmware/ for the packages): compare those trees.
    vm_commit=$(remote "git -C ~/ota-fleet-manager rev-parse --short HEAD" 2>/dev/null)
    vm_tree=$(remote "git -C ~/ota-fleet-manager rev-parse HEAD:deploy HEAD:firmware" 2>/dev/null)
    here_tree=$(git -C "$REPO_DIR" rev-parse HEAD:deploy HEAD:firmware)
    if [[ "$vm_tree" != "$here_tree" ]]; then
        die "The VM's control-plane code (commit $vm_commit) differs from this machine's. Update the VM (git pull) first."
    fi
    # Permission-only changes, docs, the .env template and the VM setup script don't change
    # what the control plane runs.
    vm_changes=$(remote "git -C ~/ota-fleet-manager -c core.fileMode=false status --porcelain -- deploy firmware \
        ':!deploy/.env.example' ':!deploy/bootstrap.sh' ':!*.md' | grep -v '^??'")
    [[ -z "$vm_changes" ]] || die "The VM has uncommitted changes to the control plane; results would not match the repository:
$vm_changes"
    vm_registry=$(remote "grep '^REGISTRY_PUBLIC_URL=' ~/ota-fleet-manager/deploy/.env | tail -n 1 | cut -d= -f2-")
    [[ "$vm_registry" == "http://$CLOUD:8080" ]] || \
        die "The VM's REGISTRY_PUBLIC_URL is '$vm_registry', not http://$CLOUD:8080. Devices only download from the address they were given (threat S4): use the same address with --cloud."
else
    for port in 8883 3000 5432 8080; do
        port_open 127.0.0.1 "$port" && die "Port $port is in use. Stop the demo or your own control plane first."
    done
    cp_compose down -v --remove-orphans >/dev/null 2>&1
fi
remove_devices
trap cleanup EXIT
trap 'exit 130' INT

# --------------------------------------------------------------------------- helpers

start_control_plane() {
    remove_devices
    cp_compose down -v --remove-orphans >/dev/null 2>&1
    local out
    if ! out=$(cp_compose up -d --build --wait --quiet-pull 2>&1); then
        printf '%s\n' "$out" | tail -n 15 | indent
        die "The control plane did not start."
    fi
}

# fleet_on VERSION N: at least N devices on VERSION, healthy and heard from recently.
fleet_on() {
    (( $(cp_psql -Atc "SELECT count(*) FROM devices WHERE current_version = '$1'
                         AND status = 'healthy' AND last_heartbeat > now() - interval '15 seconds';") >= $2 ))
}

start_fleet() {
    local n=$1 i
    remove_devices
    for i in $(seq 1 "$n"); do start_device "$i"; done
    wait_until 180 "waiting for $n devices to register on 1.0" fleet_on 1.0 "$n" \
        || die "Only $(cp_psql -Atc "SELECT count(*) FROM devices WHERE current_version = '1.0' AND status = 'healthy';") of $n devices registered on 1.0."
}

# start_rollout VERSION [PLAN]: starts a rollout to every device, in stages unless PLAN is
# empty; prints its id.
start_rollout() {
    local out stages=()
    [[ -n "${2:-}" ]] && stages=(--stages "$2")
    out=$(cli rollout start "$1" --all "${stages[@]}" 2>&1)
    sed -n 's/^Rollout \([0-9]*\) created.*/\1/p' <<<"$out" | grep . \
        || { printf '%s\n' "$out" | indent >&2; return 1; }
}

finished() {
    [[ "$(cp_psql -Atc "SELECT state IN ('completed','rolled_back') FROM rollouts WHERE id = $1;")" == t ]]
}

# measure SIZE RUN HEALTHY_ID FAULTY_ID [ALL_AT_ONCE_ID]: one row in runs.csv, one per
# service in control_plane.csv, and every decision of the run in decisions.csv.
measure() {
    local size=$1 run=$2 r1=$3 r2=$4 r3=${5:-0} main extra
    main=$(cp_psql -At -F, -v size="$size" -v run="$run" -v r1="$r1" -v r2="$r2" <<'SQL'
WITH h AS (SELECT * FROM rollouts WHERE id = :r1),
     f AS (SELECT * FROM rollouts WHERE id = :r2),
     adv AS (SELECT created_at, row_number() OVER (ORDER BY created_at) AS n
               FROM rollout_events WHERE rollout_id = :r1 AND event = 'stage_advanced'),
     ev AS (SELECT min(created_at) FILTER (WHERE event = 'halted') AS halted,
                   min(created_at) FILTER (WHERE event = 'rollback_completed') AS rolled_back
              FROM rollout_events WHERE rollout_id = :r2),
     fault AS (SELECT min(received_at) AS at FROM heartbeats, f
                WHERE reported_version = f.target_version AND received_at >= f.started_at
                  AND (error_count > 0 OR crash_count > 0)),
     dev AS (SELECT avg(cpu_percent) AS cpu_avg, max(cpu_percent) AS cpu_max,
                    avg(memory_mb) AS mem_avg, max(memory_mb) AS mem_max
               FROM heartbeats, h, f WHERE received_at BETWEEN h.started_at AND f.ended_at),
     cp AS (SELECT sum(cpu) AS cpu, sum(mem) AS mem FROM (
              SELECT service, avg(cpu_percent) AS cpu, avg(memory_mb) AS mem
                FROM control_plane_stats, h, f
               WHERE sampled_at BETWEEN h.started_at AND f.ended_at GROUP BY service) s)
SELECT :size, :run,
       (SELECT count(*) FROM rollout_devices WHERE rollout_id = :r1 AND stage = 1),
       h.state,
       round(extract(epoch FROM h.ended_at - h.started_at)::numeric, 1),
       round(extract(epoch FROM (SELECT created_at FROM adv WHERE n = 1) - h.started_at)::numeric, 1),
       round(extract(epoch FROM (SELECT created_at FROM adv WHERE n = 2)
                                - (SELECT created_at FROM adv WHERE n = 1))::numeric, 1),
       round(extract(epoch FROM h.ended_at - (SELECT max(created_at) FROM adv))::numeric, 1),
       f.state,
       (SELECT count(*) FROM rollout_devices WHERE rollout_id = :r2
           AND state IN ('commanded','updated','failed','rolled_back')
           AND verdict IS DISTINCT FROM 'not_reached'),
       (SELECT count(*) FROM rollout_devices WHERE rollout_id = :r2 AND state = 'skipped'),
       round(extract(epoch FROM ev.halted - fault.at)::numeric, 1),
       round(extract(epoch FROM ev.rolled_back - ev.halted)::numeric, 1),
       round(extract(epoch FROM ev.rolled_back - fault.at)::numeric, 1),
       round(extract(epoch FROM ev.halted - f.started_at)::numeric, 1),
       round(dev.cpu_avg::numeric, 2), round(dev.cpu_max::numeric, 2),
       round(dev.mem_avg::numeric, 1), round(dev.mem_max::numeric, 1),
       round(cp.cpu::numeric, 2), round(cp.mem::numeric, 1),
       '"' || replace(coalesce(f.halt_reason, ''), '"', '''') || '"'
  FROM h, f, ev, fault, dev, cp;
SQL
)
    extra=",,,"
    if [[ "$r3" != 0 ]]; then
        extra=","$(cp_psql -At -F, -v r3="$r3" <<'SQL'
WITH a AS (SELECT * FROM rollouts WHERE id = :r3),
     ev AS (SELECT min(created_at) FILTER (WHERE event = 'halted') AS halted,
                   min(created_at) FILTER (WHERE event = 'rollback_completed') AS rolled_back
              FROM rollout_events WHERE rollout_id = :r3),
     fault AS (SELECT min(received_at) AS at FROM heartbeats, a
                WHERE reported_version = a.target_version AND received_at >= a.started_at
                  AND (error_count > 0 OR crash_count > 0))
SELECT a.state,
       (SELECT count(*) FROM rollout_devices WHERE rollout_id = :r3
           AND state IN ('commanded','updated','failed','rolled_back')
           AND verdict IS DISTINCT FROM 'not_reached'),
       round(extract(epoch FROM ev.rolled_back - fault.at)::numeric, 1),
       round(extract(epoch FROM ev.halted - a.started_at)::numeric, 1)
  FROM a, ev, fault;
SQL
)
    fi
    echo "$main$extra" >>"$RUNS_CSV"
    cp_psql -At -F, -v size="$size" -v run="$run" -v r1="$r1" -v r2="$r2" <<'SQL' >>"$CP_CSV"
SELECT :size, :run, service,
       round(avg(cpu_percent)::numeric, 2), round(max(cpu_percent)::numeric, 2),
       round(avg(memory_mb)::numeric, 1), round(max(memory_mb)::numeric, 1)
  FROM control_plane_stats,
       (SELECT started_at FROM rollouts WHERE id = :r1) h,
       (SELECT ended_at FROM rollouts WHERE id = :r2) f
 WHERE sampled_at BETWEEN h.started_at AND f.ended_at
 GROUP BY service ORDER BY service;
SQL
    cp_psql -At -c "COPY (SELECT $size, $run, e.rollout_id, r.target_version, e.event, e.stage,
                                 e.created_at, e.actor, e.reason
                            FROM rollout_events e JOIN rollouts r ON r.id = e.rollout_id
                           WHERE e.rollout_id IN ($r1, $r2, $r3)
                           ORDER BY e.created_at, e.id) TO STDOUT WITH (FORMAT csv)" >>"$DECISIONS_CSV"
}

write_environment() {
    {
        echo "date: $(date -u +%Y-%m-%dT%H:%MZ)"
        echo "mode: $MODE"
        echo "sizes: $SIZES; runs per size: $RUNS; stages: $STAGES; health window: ${HEALTH_WINDOW_SECONDS} s"
        echo "compare all at once: $([[ "$COMPARE" == 1 ]] && echo yes || echo no)"
        echo "commit (this machine): $(git -C "$REPO_DIR" rev-parse --short HEAD)"
        echo "devices: this machine, $(nproc) CPUs, $(free -m | awk '/^Mem:/ {print $2}') MiB memory, $(uname -sr)"
        if [[ "$MODE" == cloud ]]; then
            echo "control plane: $CLOUD (VM), $(remote "nproc") CPUs, $(remote "free -m | awk '/^Mem:/ {print \$2}'") MiB memory"
            echo "control plane OS: $(remote ". /etc/os-release && echo \$PRETTY_NAME")"
            echo "commit (VM): $vm_commit"
        else
            echo "control plane: this machine (Docker Compose project $CP_PROJECT)"
        fi
    } >"$OUT/environment.txt"
}

# --------------------------------------------------------------------------- runs

banner "OTA Update Fleet Manager — scale measurements ($MODE)" \
       "Sizes: $SIZES · $RUNS run(s) each · stages $STAGES · health window ${HEALTH_WINDOW_SECONDS} s"
info "Results: $OUT"
build_images
if [[ "$MODE" == local ]]; then
    security_setup "$MQTT_SECURITY_DIR" >/dev/null || die "Could not create the broker's certificates."
fi
write_environment
printf 'STAGES=%s\nHEALTH_WINDOW_SECONDS=%s\nMODE=%s\n' "$STAGES" "$HEALTH_WINDOW_SECONDS" "$MODE" >"$OUT/settings.env"

began=$SECONDS
failures=0
size_no=0
for size in $SIZES; do
    size_no=$((size_no + 1))
    STEP_NO=$size_no
    step "Fleet of $size devices" "fresh control plane and database"
    start_control_plane
    ok "Control plane up"
    for run in $(seq 1 "$RUNS"); do
        say "${BOLD}Run $run of $RUNS${RESET} ($size devices)"
        start_fleet "$size"
        ok "$size devices registered on 1.0 (${WAITED}s)"

        r1=$(start_rollout 2.0 "$STAGES") || { bad "could not start the 2.0 rollout"; failures=$((failures + 1)); continue; }
        if wait_until 1200 "rollout $r1: 2.0 in stages $STAGES" finished "$r1"; then
            ok "rollout $r1 (2.0): $(cp_psql -Atc "SELECT upper(state) FROM rollouts WHERE id = $r1;") in ${WAITED}s"
        else
            bad "rollout $r1 (2.0) did not finish within 20 minutes"
            failures=$((failures + 1)); continue
        fi

        r2=$(start_rollout 2.1 "$STAGES") || { bad "could not start the 2.1 rollout"; failures=$((failures + 1)); continue; }
        if wait_until 600 "rollout $r2: faulty 2.1 in stages $STAGES" finished "$r2"; then
            ok "rollout $r2 (2.1): $(cp_psql -Atc "SELECT upper(state) FROM rollouts WHERE id = $r2;") in ${WAITED}s"
        else
            bad "rollout $r2 (2.1) did not finish within 10 minutes"
            failures=$((failures + 1)); continue
        fi

        r3=0
        if [[ "$COMPARE" == 1 ]]; then
            if wait_until 180 "waiting for every device to be healthy on 2.0 again" fleet_on 2.0 "$size" \
               && r3=$(start_rollout 2.1 ""); then
                if wait_until 600 "rollout $r3: faulty 2.1 to every device at once" finished "$r3"; then
                    ok "rollout $r3 (2.1, all at once): $(cp_psql -Atc "SELECT upper(state) FROM rollouts WHERE id = $r3;") in ${WAITED}s"
                else
                    bad "rollout $r3 (2.1, all at once) did not finish within 10 minutes"; r3=0
                fi
            else
                bad "could not start the all-at-once rollout"; r3=0
            fi
        fi

        measure "$size" "$run" "$r1" "$r2" "$r3"
        tail -n 1 "$RUNS_CSV" | indent
        echo
    done
done

python3 -I "$REPO_DIR/tools/measure_report.py" "$OUT" || warn "Could not write results.md"
echo
ok "Finished in $(( (SECONDS - began) / 60 )) min. Results in $OUT"
((failures == 0)) || { bad "$failures run(s) did not finish; see $LOG"; exit 1; }
