# Scale measurements

Runs per size: 10 devices: 3, 25 devices: 3, 50 devices: 3. Each run: a staged rollout of 2.0 (stages 10%, 50%, 100%), a staged rollout of faulty 2.1, and, where measured, faulty 2.1 to every device at once, with a 60 s health window and the default health limits. Control plane: cloud. Values are the mean, with the range over the runs in brackets.

## Outcomes

| Fleet | Canary devices | 2.0 rollouts completed | 2.1 rollouts rolled back | Devices that received 2.1 | Devices skipped | Fleet exposed (%) | All at once: devices that received 2.1 | All at once: fleet exposed (%) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 10 | 1 | 3 of 3 | 3 of 3 | 1 | 9 | 10 | 10 | 100 |
| 25 | 3 | 3 of 3 | 3 of 3 | 3 | 22 | 12 | 25 | 100 |
| 50 | 5 | 3 of 3 | 3 of 3 | 5 | 45 | 10 | 50 | 100 |

## Timings

| Measure | 10 devices | 25 devices | 50 devices |
| --- | --- | --- | --- |
| Staged rollout of 2.0, start to completed (s) | 193 (189–197) | 196 (194–196) | 196 (195–197) |
| Stage 1 (canary) (s) | 64.0 (61.4–65.4) | 63.0 (62.4–63.4) | 64.1 (63.4–65.4) |
| Stage 2 (s) | 65.7 (65.3–66.4) | 66.4 | 65.8 (65.5–66.5) |
| Stage 3 (s) | 63.7 (62.3–65.4) | 66.1 (65.4–66.4) | 66.5 |
| First faulty heartbeat to halt (s) | 2.1 (0.2–5.1) | 0.5 (0.2–0.8) | 3.3 (1.0–4.4) |
| Halt to rollback completed (s) | 1.0 | 1.0 | 1.0 |
| First faulty heartbeat to rollback completed (s) | 3.1 (1.2–6.1) | 1.5 (1.2–1.8) | 4.3 (2.0–5.5) |
| 2.1 rollout start to halt (s) | 15.1 (14.1–16.1) | 13.8 (13.1–15.1) | 14.4 (13.1–15.1) |
| All at once: first faulty heartbeat to rollback completed (s) | 4.1 (3.4–4.6) | 3.8 (3.5–4.5) | 3.4 (3.3–3.5) |
| All at once: 2.1 rollout start to halt (s) | 13.8 (13.1–14.1) | 13.5 (13.1–14.1) | 13.1 |

## Resource use

Averaged over each run, from the devices' heartbeats and the stats collector.

| Measure | 10 devices | 25 devices | 50 devices |
| --- | --- | --- | --- |
| Device CPU, average (% of one core) | 0.1 (0.1–0.1) | 0.1 (0.1–0.1) | 0.1 |
| Device CPU, peak (% of one core) | 1.6 (1.4–1.8) | 2.1 (1.8–2.5) | 2.2 (1.9–2.3) |
| Device memory, average (MiB) | 25.4 (25.2–25.6) | 24.7 (24.5–24.9) | 25.2 (25.1–25.3) |
| Device memory, peak (MiB) | 27.6 (27.3–27.8) | 26.9 (26.7–27.1) | 29.3 (28.7–30.3) |
| Control plane CPU, all services (% of one core) | 17.8 (17.3–18.5) | 19.6 (18.8–20.5) | 21.9 (21.3–22.3) |
| Control plane memory, all services (MiB) | 233 (224–240) | 238 (226–248) | 234 (223–241) |

## Control plane by service

Average CPU (% of one core) and memory (MiB) over each run.

| Service | 10 devices | 25 devices | 50 devices |
| --- | --- | --- | --- |
| grafana | 3.0 (2.9–3.2) % · 103 (95–108) MiB | 3.4 (3.1–3.6) % · 101 (92–106) MiB | 3.4 (3.4–3.5) % · 103 (95–108) MiB |
| mosquitto | 1.6 (1.5–1.6) % · 4.5 MiB | 1.7 (1.6–1.8) % · 4.7 (4.4–5.0) MiB | 1.8 (1.8–1.8) % · 6.4 (6.0–6.8) MiB |
| orchestrator | 1.0 (1.0–1.1) % · 25.6 (25.5–25.7) MiB | 1.4 (1.4–1.5) % · 25.6 (25.5–25.7) MiB | 2.1 (1.9–2.3) % · 25.6 (25.4–25.7) MiB |
| postgres | 10.2 (9.9–10.8) % · 43.4 (42.9–43.8) MiB | 11.0 (10.6–11.6) % · 51.3 (49.2–54.3) MiB | 12.4 (11.7–12.9) % · 42.9 (41.6–43.9) MiB |
| software-registry | 1.8 (1.8–1.9) % · 35.1 (34.8–35.4) MiB | 1.9 (1.9–2.0) % · 33.8 (32.7–35.2) MiB | 2.1 (2.0–2.2) % · 34.1 (33.1–35.1) MiB |
| stats-collector | 0.1 (0.1–0.1) % · 22.1 MiB | 0.1 (0.1–0.1) % · 22.0 (22.0–22.1) MiB | 0.1 (0.1–0.1) % · 22.1 MiB |

## Halt reasons (2.1)

- automatic (stage 1 of 3): device-001 unhealthy: crashed 1 time within 16 s of updating to 2.1 (limit 0)
- automatic (stage 1 of 3): device-001 unhealthy: reported 15 errors within 13 s of updating to 2.1 (limit 10)
- automatic (stage 1 of 3): device-001 unhealthy: reported 20 errors within 14 s of updating to 2.1 (limit 10)
- automatic (stage 1 of 3): device-001 unhealthy: reported 20 errors within 15 s of updating to 2.1 (limit 10)
- automatic (stage 1 of 3): device-001 unhealthy: reported 25 errors within 15 s of updating to 2.1 (limit 10)
- automatic (stage 1 of 3): device-002 unhealthy: reported 15 errors within 13 s of updating to 2.1 (limit 10)
- automatic (stage 1 of 3): device-003 unhealthy: reported 15 errors within 13 s of updating to 2.1 (limit 10)
