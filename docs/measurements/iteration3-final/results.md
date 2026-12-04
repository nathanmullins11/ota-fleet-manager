# Scale measurements

Runs per size: 10 devices: 1. Each run: a staged rollout of 2.0 (stages 1, 3, 6), a staged rollout of faulty 2.1, and, where measured, faulty 2.1 to every device at once, with a 60 s health window and the default health limits. Control plane: cloud. Values are the mean, with the range over the runs in brackets.

## Outcomes

| Fleet | Canary devices | 2.0 rollouts completed | 2.1 rollouts rolled back | Devices that received 2.1 | Devices skipped | Fleet exposed (%) | All at once: devices that received 2.1 | All at once: fleet exposed (%) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 10 | 1 | 1 of 1 | 1 of 1 | 1 | 9 | 10 | — | — |

## Timings

| Measure | 10 devices |
| --- | --- |
| Staged rollout of 2.0, start to completed (s) | 197 |
| Stage 1 (canary) (s) | 64.4 |
| Stage 2 (s) | 66.4 |
| Stage 3 (s) | 66.4 |
| First faulty heartbeat to halt (s) | 0.1 |
| Halt to rollback completed (s) | 1.0 |
| First faulty heartbeat to rollback completed (s) | 1.1 |
| 2.1 rollout start to halt (s) | 15.1 |
| All at once: first faulty heartbeat to rollback completed (s) | — |
| All at once: 2.1 rollout start to halt (s) | — |

## Resource use

Averaged over each run, from the devices' heartbeats and the stats collector.

| Measure | 10 devices |
| --- | --- |
| Device CPU, average (% of one core) | 0.1 |
| Device CPU, peak (% of one core) | 1.6 |
| Device memory, average (MiB) | 25.5 |
| Device memory, peak (MiB) | 27.6 |
| Control plane CPU, all services (% of one core) | 17.6 |
| Control plane memory, all services (MiB) | 226 |

## Control plane by service

Average CPU (% of one core) and memory (MiB) over each run.

| Service | 10 devices |
| --- | --- |
| grafana | 2.8 % · 91.5 MiB |
| mosquitto | 1.6 % · 3.9 MiB |
| orchestrator | 1.0 % · 25.5 MiB |
| postgres | 10.1 % · 50.7 MiB |
| software-registry | 1.9 % · 32.6 MiB |
| stats-collector | 0.1 % · 22.1 MiB |

## Halt reasons (2.1)

- automatic (stage 1 of 3): device-001 unhealthy: reported 25 errors within 15 s of updating to 2.1 (limit 10)
