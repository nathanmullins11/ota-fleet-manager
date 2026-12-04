# ota-fleet-manager

[![CI](https://github.com/nathanmullins11/ota-fleet-manager/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/nathanmullins11/ota-fleet-manager/actions/workflows/ci.yml)
[![tests](https://nathanmullins11.github.io/ota-fleet-manager/badges/tests.svg)](https://nathanmullins11.github.io/ota-fleet-manager/)
[![coverage](https://nathanmullins11.github.io/ota-fleet-manager/badges/coverage.svg)](https://nathanmullins11.github.io/ota-fleet-manager/coverage/)
[![end-to-end](https://nathanmullins11.github.io/ota-fleet-manager/badges/e2e.svg)](https://nathanmullins11.github.io/ota-fleet-manager/)

SENG 650: Over-the-Air (OTA) Update Fleet Manager: staged firmware rollout and automatic rollback for IoT devices, built on a cloud control plane

## Demo

`demo/local/demo.sh` runs a scripted demo with everything on one computer. For the control plane on the cloud VM and devices on your computer, run `demo/cloud/control-plane.sh` on the VM and `demo/cloud/devices.sh <vm-ip>` locally. See [demo/README.md](demo/README.md).

## Scale measurements

`tools/measure.sh` measures staged rollout and automatic rollback at fleet sizes of 10, 25 and 50 devices, with the real 60 s health window. In each run, N fresh devices on 1.0 get a staged rollout of 2.0 (stages 10%, 50%, 100%), then of faulty 2.1, which should halt in stage 1 and roll back, and then, for comparison, faulty 2.1 to every device at once.

```bash
tools/measure.sh                        # 10, 25 and 50 devices, 3 runs each (about 45 minutes)
tools/measure.sh --sizes 50 --runs 1    # one quick run
tools/measure.sh --cloud <vm-ip> --ssh-key ~/.ssh/<key>.pem
                                        # control plane on the VM, devices on this machine
tools/measure.sh --stages 1,3,6 --no-compare   # another stage plan, no all-at-once rollout
```

It records rollout and stage times, the time from the first faulty heartbeat to the completed rollback, the share of the fleet that received 2.1 (staged and all at once), and device and control-plane CPU and memory. Results go to `docs/measurements/<local|cloud>-<date>/`: `runs.csv` and `control_plane.csv` hold the raw numbers, `decisions.csv` every rollout decision, `environment.txt` the machines and commit, and `results.md` the mean and range per size (`tools/measure_report.py`). Locally, the script uses ports 8883, 3000, 5432 and 8080, so stop the demo or your own control plane first. With `--cloud`, the VM must run the control plane from `demo/cloud/control-plane.sh` on the same code, and `demo/cloud/ca.crt` and `device.env` must be copied from it (see `tools/measure.sh --help`); the VM's database is wiped for each fleet size.

Results used in the final report: [`docs/measurements/cloud-2026-12-03`](docs/measurements/cloud-2026-12-03/results.md) and the Iteration 3 final test, [`docs/measurements/iteration3-final`](docs/measurements/iteration3-final/results.md).

## Tests and CI

```bash
pip install -r tests/requirements.txt
pytest -m "unit or component" --cov    # unit + component tests, coverage report (.coveragerc)
                                       # orchestrator database tests need a throwaway Postgres:
docker run -d --name ota-test-db -p 5433:5432 -e POSTGRES_USER=ota -e POSTGRES_PASSWORD=test \
    -e POSTGRES_DB=ota_test postgres:16
OTA_TEST_DB="host=localhost port=5433 user=ota password=test dbname=ota_test" pytest -m component
pip install ruff==0.17.4 && ruff check .   # Python lint (ruff.toml)
demo/local/demo.sh --auto              # end-to-end: exits 1 if any check is NOT WORKING
```

GitHub Actions (`.github/workflows/ci.yml`) runs on every pull request and push to `main`:

| Job | What it checks |
|---|---|
| tests | Unit and component tests on Python 3.12, including the orchestrator's rollout and device registry code against a real Postgres (service container); fails if coverage drops below the floor in `.coveragerc` (coverage summary on the run page) |
| lint | ruff: unused or undefined names and likely bugs |
| shellcheck | Every shell script |
| docker | Both Compose files are valid and every image builds |
| e2e | The full local demo on the runner: real control plane and 5 real devices; every check must pass. Its output is attached to the run |
| dashboard | Builds the [test dashboard](https://nathanmullins11.github.io/ota-fleet-manager/) from the results above: headline numbers, tests by layer, coverage by component with the line-by-line report, and every test. Published to GitHub Pages on pushes to `main`; on pull requests it is attached to the run (artifact `github-pages`) |

Each run also has **Test results** checks listing every test, with failures linked to their line.

**One-time setup for the dashboard:** in the repository's Settings → Pages, set Source to **GitHub Actions**. Until the first push to `main` after that, the badges above show as broken images.
