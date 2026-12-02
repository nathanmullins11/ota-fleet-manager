# Database Schema

Documentation for `deploy/registries/postgres/init.sql`, the PostgreSQL schema behind the OTA Fleet Manager registries.

- **Owners:** Nathan / David
- **Database:** PostgreSQL 16, running as a container in the control plane
- **Status:** Current as of 3.0.0 (Iteration 3): `init.sql` plus migrations 001 to 005.

## 1. Purpose

The orchestrator needs to remember three things:

1. **What the fleet looks like right now.** Which devices exist, what version each runs, whether each is healthy.
2. **What the fleet has been doing.** A history of reports, so the dashboard can chart trends and the experiments can measure timing.
3. **What rollouts have happened.** Which version was released, how far it got, why it stopped, and what the orchestrator decided along the way.

The database is the **device registry** from the architecture. The **software registry** (the package files) lives in the file server, and the `firmware_versions` table here holds the metadata that points to those files.

## 2. Applying the schema

The Compose file mounts `init.sql` into the Postgres container:

```yaml
volumes:
  - ./postgres/init.sql:/docker-entrypoint-initdb.d/init.sql:ro
```

PostgreSQL runs files in that folder **only when the data volume is first created**. To apply changes after editing:

```bash
docker compose down -v     # deletes the database volume and all data
docker compose up -d
```

This is acceptable during development. Once real experiment data exists, back it up first.

## 3. Overview

| Table | Purpose | First needed |
|---|---|---|
| `devices` | Current state of each device (one row per device) | Iteration 1 |
| `heartbeats` | Every report received (history) | Iteration 1 |
| `firmware_versions` | Metadata for each package in the software registry | Iteration 1 |
| `rollouts` | One row per release of a version to the fleet, with its stage plan and health limits | Iteration 2 |
| `rollout_devices` | Each device's stage, state and health verdict within a rollout | Iteration 2 |
| `rollout_events` | Log of every orchestrator decision with its reason and who made it | Iteration 2 |
| `rejected_messages` | Messages the orchestrator rejected and forged commands devices refused | Iteration 3 |
| `control_plane_stats` | CPU and memory of each control-plane container | Iteration 3 |
| `fleet_overview` (view) | `devices` plus seconds since last heartbeat | Iteration 1 |
| `rollout_groups` | Unused. Created in Iteration 1 for fixed stages; stages are now per rollout (`rollout_devices.stage`) | Iteration 1 |

The diagram shows the main columns of each table; section 4 and `init.sql` have the rest. `rollout_groups` and the `devices.rollout_group` column that points to it are left out: nothing reads or writes them since staged rollouts (migration 004). A rendered copy is in `docs/visuals/database.png`.

```mermaid
erDiagram
    DEVICES ||--o{ HEARTBEATS : "reports"
    FIRMWARE_VERSIONS ||--o{ ROLLOUTS : "target / rollback"
    ROLLOUTS ||--o{ ROLLOUT_DEVICES : "includes"
    DEVICES ||--o{ ROLLOUT_DEVICES : "takes part in"
    ROLLOUTS ||--o{ ROLLOUT_EVENTS : "logs"

    DEVICES {
        text device_id PK
        text current_version
        text previous_version "kept for rollback"
        text status
        int error_count
        int crash_count
        real cpu_percent
        real memory_mb
        timestamptz last_heartbeat
    }
    HEARTBEATS {
        bigint id PK
        text device_id FK
        text reported_version
        text status
        int error_count
        int crash_count
        real cpu_percent
        real memory_mb
        timestamptz reported_at "device clock"
        timestamptz received_at "orchestrator clock"
    }
    FIRMWARE_VERSIONS {
        text version PK
        text checksum_sha256
        text package_path
        text notes
    }
    ROLLOUTS {
        bigint id PK
        text target_version FK
        text rollback_version FK
        text state
        text stage_plan "e.g. 1,3,6"
        int stage_count
        int current_stage
        int health_window_seconds
        int max_crashes
        int max_errors
        int max_failed_devices
        int unresponsive_seconds
        text halt_reason
        timestamptz started_at
        timestamptz ended_at
    }
    ROLLOUT_DEVICES {
        bigint rollout_id PK, FK
        text device_id PK, FK
        int stage
        text state
        timestamptz window_started_at
        text verdict
        text verdict_reason
    }
    ROLLOUT_EVENTS {
        bigint id PK
        bigint rollout_id FK
        text event
        int stage
        text reason
        text actor "operator or orchestrator"
        timestamptz created_at
    }
    REJECTED_MESSAGES {
        bigint id PK
        text device_id "not a foreign key"
        text topic
        text kind
        text reason
        timestamptz received_at
    }
    CONTROL_PLANE_STATS {
        bigint id PK
        text service
        real cpu_percent
        real memory_mb
        timestamptz sampled_at
    }
```

## 4. Tables

### `devices`

The current state of the fleet. The orchestrator updates a device's row on every heartbeat, so the dashboard and rollout logic read one row per device rather than scanning history.

| Column | Meaning |
|---|---|
| `device_id` | Unique ID chosen by the fleet launcher, for example `device-001` |
| `current_version` | Last version the device reported |
| `previous_version` | The version the device keeps locally for rollback |
| `status` | One of the allowed status values (section 6) |
| `error_count` | Errors the device reported in its latest heartbeat |
| `crash_count` | Firmware crashes the device reported in its latest heartbeat |
| `rollout_group` | The stage in which this device receives updates |
| `last_heartbeat` | When the orchestrator last heard from the device |
| `registered_at`, `updated_at` | Bookkeeping timestamps |

### `heartbeats`

Append-only history. Every report becomes a row. It has two timestamps on purpose: `reported_at` is the device's own clock, and `received_at` is the orchestrator's clock when the message arrived. Experiments should measure timing from `received_at`, since all of those values come from one clock.

### `firmware_versions`

One row per package: version string, SHA-256 checksum (the agent verifies it before installing), the location of the package in the software registry, and a free-text note such as `healthy` or `faulty: crashes on start`. It is seeded with a placeholder `1.0`.

### `rollout_groups`

Four seeded stages: `canary` (1), `stage_10` (2), `stage_50` (3), `stage_100` (4). **Unused:** this was the Iteration 1 plan for fixed stages. Staged rollouts (migration 004) store each device's stage per rollout in `rollout_devices.stage` instead, so the stage plan can differ between rollouts. The table and `devices.rollout_group` are kept so existing databases need no destructive migration.

### `rollouts`, `rollout_devices`, `rollout_events`

Used from Iteration 2 for manual rollouts (`orchestrator/cli.py`); Iteration 3 adds stages and automatic halts.

**Life cycle** (`rollouts.state`): `pending` (created by the CLI) → `in_progress` (commands sent) → `completed` (every device answered). A rollback request sets `halted`; once every device has answered the rollback commands, `rolled_back`. Per device (`rollout_devices.state`): `pending` → `commanded` → `updated` or `failed`; after a rollback request `commanded` → `rolled_back` or `failed`. The rules are in `orchestrator/rollout_logic.py`. When a device reports `update_succeeded`, `devices.previous_version` is set to the rollout's `rollback_version`. Health evaluation (migration `002_health_evaluation.sql`): `rollouts` stores the health limits it is judged by (`health_window_seconds`, `max_crashes`, `max_errors`, `max_failed_devices`, `unresponsive_seconds`); `rollout_devices` gets `window_started_at` (when `update_succeeded` arrived) and a `verdict` (`healthy`, `unhealthy`, `unresponsive`, `failed_update`, `no_reply`, `not_reached`) with `verdict_reason` and `verdict_at`. Each verdict is also a `device_verdict` entry in `rollout_events`. An automatic halt is a `halted` event whose reason starts with `automatic:` (or `automatic (stage N of M):` in a staged rollout).

### Staged rollout (migration `004_staged_rollout.sql`)

- `rollouts.stage_count` and `rollouts.stage_plan` (as given, e.g. `1,3,6`); `rollouts.current_stage` is the stage being rolled out (1 = first).
- `rollout_devices.stage`: the stage the device is updated in (assigned in device-ID order).
- `rollout_devices.state` gains `skipped`: a device in a later stage that never received the update because the rollout halted first.
- Each stage change is a `stage_advanced` event in `rollout_events`, with the stage it starts and why.

### `rejected_messages`, `control_plane_stats` (migration `003_resources_and_security.sql`)

- `rejected_messages`: every message the orchestrator rejected (`invalid_message`) and every forged command a device refused (`refused_command`), with the device, topic, reason and the start of the message. No foreign key: the device may not be registered.
- `control_plane_stats`: CPU (percent of one core) and memory (MiB) of each control-plane container, every 5 seconds, written by the stats collector and kept 24 hours.
- `devices` and `heartbeats` also gained `cpu_percent` and `memory_mb` (optional heartbeat fields), and `fleet_overview` shows them.

- `rollouts` records the release: the version being rolled out, the `rollback_version` (last known good), the state, the current stage, and a `halt_reason` if it stopped.
- `rollout_devices` records, per device, whether it was commanded, updated, failed, or rolled back. Counting these gives **percent of fleet exposed** to a bad update.
- `rollout_events` logs each decision (started, stage advanced, halted, rollback started, rollback completed, completed) with a reason. This satisfies the requirement that every rollout decision is recorded, and it is the source for **time to detect** and **time to roll back**.

## 5. Design decisions

| Decision | Why | Alternative considered |
|---|---|---|
| **Separate `devices` and `heartbeats` tables** | `devices` answers "what is true now" with one row per device, so rollout checks stay fast. `heartbeats` keeps history for charts and experiments. | One table with only heartbeats. Every "current state" question would need a latest-row-per-device query. |
| **Text `CHECK` constraints instead of enum types** | Adding a status value is a one-line change. Postgres enums are awkward to modify. | `CREATE TYPE ... AS ENUM` |
| **`current_version` is not a foreign key** | If a device reports a version the registry doesn't know, the heartbeat should still be recorded. A rejected insert would hide the problem. | Foreign key to `firmware_versions`. Stricter, but a typo would drop data silently. |
| **Version strings as the primary key** | Versions are unique and readable (`2.1`), which makes queries and logs easier to understand. | A numeric surrogate key. Not worth the extra joins here. |
| **A device's stage is stored per rollout (`rollout_devices.stage`)** | Each rollout has its own stage plan (`1,3,6` or `10%,50%,100%`), so a device can be in a different stage in each rollout. The plan as given is kept in `rollouts.stage_plan`. | Fixed groups per device (`rollout_groups`, the Iteration 1 plan). Every rollout would have to use the same stages. |
| **Rollout tables included from Iteration 1** | `init.sql` only runs on a fresh volume, so adding tables later means wiping data. They stay empty until used. | Add them in Iteration 3. Delete them from `init.sql` if you want a minimal Iteration 1. |
| **The orchestrator, not the database, decides "offline"** | The threshold is a tunable setting (for example 30 seconds). The `fleet_overview` view only exposes the age of the last heartbeat. | A computed offline flag in the schema. This would bake a threshold into SQL. |
| **`ON DELETE CASCADE` on child tables** | Removing a test device or rollout cleans up its history. | Restrict deletes. Safer in production, but annoying while developing. |
| **Timestamps as `timestamptz`** | Avoids time zone mistakes between the VM, laptop, and containers. | Plain `timestamp` |

## 6. Contract with the device agent and orchestrator

These values must match exactly between the agent, the orchestrator, and the database.

**Status values:** `unknown`, `healthy`, `degraded`, `unhealthy`, `updating`, `offline`

**Heartbeat message to column mapping** (to be confirmed against the topic and message formats):

| Message field | Database column |
|---|---|
| device ID | `devices.device_id`, `heartbeats.device_id` |
| version | `devices.current_version`, `heartbeats.reported_version` |
| status | `devices.status`, `heartbeats.status` |
| error count | `devices.error_count`, `heartbeats.error_count` |
| crash count | `devices.crash_count`, `heartbeats.crash_count` |
| device timestamp | `heartbeats.reported_at` |
| (set on arrival) | `devices.last_heartbeat`, `heartbeats.received_at` |

If the agent sends more fields (CPU, uptime, error rate), add columns to `heartbeats` now, before the first data is collected.

**Recording a heartbeat** uses an upsert on `devices`, then an insert into `heartbeats`:

```sql
INSERT INTO devices (device_id, current_version, status, error_count, crash_count, last_heartbeat)
VALUES (%(id)s, %(version)s, %(status)s, %(errors)s, %(crashes)s, now())
ON CONFLICT (device_id) DO UPDATE
  SET current_version = EXCLUDED.current_version,
      status          = EXCLUDED.status,
      error_count     = EXCLUDED.error_count,
      crash_count     = EXCLUDED.crash_count,
      last_heartbeat  = EXCLUDED.last_heartbeat,
      updated_at      = now();

INSERT INTO heartbeats (device_id, reported_version, status, error_count, crash_count, reported_at)
VALUES (%(id)s, %(version)s, %(status)s, %(errors)s, %(crashes)s, %(device_ts)s);
```

Run both statements in one transaction so the two tables never disagree.

**Upgrading an existing database.** `init.sql` only runs when the Postgres volume is empty. To add `crash_count` to a database created before it existed, without losing data:

```bash
docker compose exec -T postgres psql -U ota -d ota < registries/postgres/migrations/001_crash_count.sql
```

The migration is safe to run more than once. Alternatively, `docker compose down -v` deletes the volume so `init.sql` runs again on the next start (all device and heartbeat data is lost).

## 7. Example queries

These are starting points for the experiments. The Grafana dashboard's own queries are in `deploy/grafana/dashboards/fleet.json`; it reads through the read-only `dashboard_reader` login, which the orchestrator creates at start-up.

**Devices by version and status**

```sql
SELECT current_version, status, COUNT(*) AS devices
FROM devices
GROUP BY current_version, status
ORDER BY current_version, status;
```

**Devices that may be offline** (no heartbeat in 30 seconds)

```sql
SELECT device_id, seconds_since_heartbeat
FROM fleet_overview
WHERE seconds_since_heartbeat > 30;
```

**Error trend over time**

```sql
SELECT date_trunc('minute', received_at) AS time, SUM(error_count) AS errors
FROM heartbeats
GROUP BY 1
ORDER BY 1;
```

**Percent of the fleet exposed to each rollout**

```sql
SELECT r.id AS rollout_id,
       r.target_version,
       ROUND(100.0 * COUNT(*) FILTER (
             WHERE rd.state IN ('commanded', 'updated', 'failed', 'rolled_back'))
             / NULLIF((SELECT COUNT(*) FROM devices), 0), 1) AS percent_exposed
FROM rollouts r
JOIN rollout_devices rd ON rd.rollout_id = r.id
GROUP BY r.id, r.target_version;
```

**Seconds from rollout start to halt, and from halt to rollback complete**

```sql
SELECT rollout_id,
       EXTRACT(EPOCH FROM (
         MIN(created_at) FILTER (WHERE event = 'halted')
         - MIN(created_at) FILTER (WHERE event = 'started'))) AS seconds_to_halt,
       EXTRACT(EPOCH FROM (
         MIN(created_at) FILTER (WHERE event = 'rollback_completed')
         - MIN(created_at) FILTER (WHERE event = 'halted'))) AS seconds_to_rollback
FROM rollout_events
GROUP BY rollout_id;
```

Start-to-halt is a coarse proxy for detection time. For a precise figure, add an event when the faulty version is first applied.

## 8. Known limitations

- **No automatic cleanup of `heartbeats`.** At 50 devices reporting every few seconds the table grows quickly. For this project's duration that is fine. If it becomes a problem, delete old rows or aggregate them.
- **Single database, no replication.** If the container's volume is lost, so is the data. Back up before important experiment runs.
- **No authentication model for devices yet.** Any device ID is accepted. Per-device credentials belong with TLS and broker authentication.
- **Rollout state is only as accurate as the orchestrator.** The database records what the orchestrator tells it, so a crash mid-rollout can leave a rollout stuck in `in_progress`. The orchestrator should reconcile state on startup.

## 9. Change log

| Date | Change |
|---|---|
| Iteration 1 | Initial schema |