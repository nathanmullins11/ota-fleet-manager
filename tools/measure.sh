#!/usr/bin/env bash
# Scale measurements (issue #52): staged rollout and automatic rollback at 10, 25 and 50
# devices, with the real health settings. Control plane and devices on this machine.
#
#   tools/measure.sh                       # 10, 25 and 50 devices, 3 runs each (about 1 hour)
#   tools/measure.sh --sizes 10 --runs 1   # quick check (about 7 minutes)
#   tools/measure.sh --out DIR             # where to write results (default docs/measurements/...)
#   tools/measure.sh --keep                # leave the last control plane and devices running
#
# Each run starts N fresh devices on firmware 1.0, then:
#   1. rolls out 2.0 to every device in stages 10%,50%,100% (healthy: every stage must pass)
#   2. rolls out faulty 2.1 the same way (should halt in stage 1 and roll back)
# and reads the timings and resource use from the database. Each fleet size gets a fresh
# control plane and database. Results: runs.csv and control_plane.csv (one row per run, and
# per run and service), and results.md (mean and range per size, from tools/measure_report.py).
set -uo pipefail

SIZES="10 25 50"
RUNS=3
OUT=""
KEEP=0
STAGES="10%,50%,100%"
while (($#)); do
    case "$1" in
        --sizes) SIZES=${2:-}; shift ;;
        --runs) RUNS=${2:-}; shift ;;
        --out) OUT=${2:-}; shift ;;
        --keep) KEEP=1 ;;
        -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
    esac
    shift
done
SIZES=${SIZES//,/ }
for n in $SIZES; do
    if ! [[ "$n" =~ ^[0-9]+$ ]] || ((n < 1 || n > 50)); then echo "--sizes: numbers from 1 to 50" >&2; exit 2; fi
done
if ! [[ "$RUNS" =~ ^[0-9]+$ ]] || ((RUNS < 1)); then echo "--runs: a number of 1 or more" >&2; exit 2; fi

export AUTO=1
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
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export MQTT_SECURITY_DIR="$REPO_DIR/demo/.generated"
export CA_CERT="$MQTT_SECURITY_DIR/ca.crt"
# The real settings, not the demo's shortened ones: these are what the requirements mean.
export HEALTH_WINDOW_SECONDS=60
export OTA_OPERATOR=measure

# shellcheck source=demo/lib/common.sh
source "$REPO_DIR/demo/lib/common.sh"

OUT=${OUT:-$REPO_DIR/docs/measurements/local-$(date +%Y%m%d-%H%M)}
mkdir -p "$OUT"
RUNS_CSV="$OUT/runs.csv"
CP_CSV="$OUT/control_plane.csv"
LOG="$OUT/measure.log"
RUN_COLUMNS="size,run,canary_devices,healthy_state,healthy_total_s,stage1_s,stage2_s,stage3_s,\
faulty_state,faulty_devices_updated,faulty_devices_skipped,fault_detect_s,rollback_s,\
fault_to_rollback_s,update_to_halt_s,device_cpu_avg,device_cpu_max,device_mem_avg_mib,\
device_mem_max_mib,cp_cpu_avg,cp_mem_avg_mib,halt_reason"
[[ -s "$RUNS_CSV" ]] || echo "$RUN_COLUMNS" >"$RUNS_CSV"
[[ -s "$CP_CSV" ]] || echo "size,run,service,cpu_avg,cpu_max,mem_avg_mib,mem_max_mib" >"$CP_CSV"
exec > >(tee -a "$LOG") 2>&1

cleanup() {
    echo
    if [[ "$KEEP" == 1 ]]; then
        info "Left running (--keep). Remove later with:"
        info "  docker rm -f \$(docker ps -aq --filter label=$DEMO_LABEL)"
        info "  POSTGRES_PASSWORD=unused docker compose -p $CP_PROJECT -f deploy/docker-compose.yml down -v"
        return
    fi
    info "Cleaning up: removing the devices and the measurement control plane..."
    remove_devices
    cp_compose down -v --remove-orphans >/dev/null 2>&1
}

require_docker
check_no_other_devices
for port in 8883 3000 5432 8080; do
    port_open 127.0.0.1 "$port" && die "Port $port is in use. Stop the demo or your own control plane first."
done
remove_devices
cp_compose down -v --remove-orphans >/dev/null 2>&1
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

registered_on_1_0() {
    (( $(cp_psql -Atc "SELECT count(*) FROM devices WHERE current_version = '1.0'
                         AND status = 'healthy' AND last_heartbeat > now() - interval '15 seconds';") >= $1 ))
}

start_fleet() {
    local n=$1 i
    remove_devices
    for i in $(seq 1 "$n"); do start_device "$i"; done
    wait_until 120 "waiting for $n devices to register on 1.0" registered_on_1_0 "$n" \
        || die "Only $(cp_psql -Atc "SELECT count(*) FROM devices WHERE current_version = '1.0' AND status = 'healthy';") of $n devices registered on 1.0."
}

# start_rollout VERSION: starts a staged rollout to every device; prints its id.
start_rollout() {
    local out
    out=$(cli rollout start "$1" --all --stages "$STAGES" 2>&1)
    sed -n 's/^Rollout \([0-9]*\) created.*/\1/p' <<<"$out" | grep . \
        || { printf '%s\n' "$out" | indent >&2; return 1; }
}

finished() {
    [[ "$(cp_psql -Atc "SELECT state IN ('completed','rolled_back') FROM rollouts WHERE id = $1;")" == t ]]
}

# measure SIZE RUN HEALTHY_ID FAULTY_ID: one row in runs.csv, one per service in control_plane.csv.
measure() {
    local size=$1 run=$2 r1=$3 r2=$4
    cp_psql -At -F, -v size="$size" -v run="$run" -v r1="$r1" -v r2="$r2" <<'SQL' >>"$RUNS_CSV"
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
}

# --------------------------------------------------------------------------- runs

banner "OTA Update Fleet Manager — scale measurements" \
       "Sizes: $SIZES · $RUNS run(s) each · stages $STAGES · health window ${HEALTH_WINDOW_SECONDS} s"
info "Results: $OUT"
build_images
security_setup "$MQTT_SECURITY_DIR" >/dev/null || die "Could not create the broker's certificates."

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

        r1=$(start_rollout 2.0) || { bad "could not start the 2.0 rollout"; failures=$((failures + 1)); continue; }
        if wait_until 1200 "rollout $r1: 2.0 in stages $STAGES" finished "$r1"; then
            ok "rollout $r1 (2.0): $(cp_psql -Atc "SELECT upper(state) FROM rollouts WHERE id = $r1;") in ${WAITED}s"
        else
            bad "rollout $r1 (2.0) did not finish within 20 minutes"
            failures=$((failures + 1)); continue
        fi

        r2=$(start_rollout 2.1) || { bad "could not start the 2.1 rollout"; failures=$((failures + 1)); continue; }
        if wait_until 600 "rollout $r2: faulty 2.1 in stages $STAGES" finished "$r2"; then
            ok "rollout $r2 (2.1): $(cp_psql -Atc "SELECT upper(state) FROM rollouts WHERE id = $r2;") in ${WAITED}s"
        else
            bad "rollout $r2 (2.1) did not finish within 10 minutes"
            failures=$((failures + 1)); continue
        fi

        measure "$size" "$run" "$r1" "$r2"
        tail -n 1 "$RUNS_CSV" | indent
        echo
    done
done

python3 -I "$REPO_DIR/tools/measure_report.py" "$OUT" || warn "Could not write results.md"
echo
ok "Finished in $(( (SECONDS - began) / 60 )) min. Results in $OUT"
((failures == 0)) || { bad "$failures run(s) did not finish; see $LOG"; exit 1; }
