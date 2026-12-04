"""Scale measurement summary (tools/measure_report.py): the numbers that go in the final report."""
import pytest

pytestmark = pytest.mark.unit

COLUMNS = ("size,run,canary_devices,healthy_state,healthy_total_s,stage1_s,stage2_s,stage3_s,"
           "faulty_state,faulty_devices_updated,faulty_devices_skipped,fault_detect_s,rollback_s,"
           "fault_to_rollback_s,update_to_halt_s,device_cpu_avg,device_cpu_max,"
           "device_mem_avg_mib,device_mem_max_mib,cp_cpu_avg,cp_mem_avg_mib,halt_reason,"
           "all_at_once_state,all_at_once_devices_updated,all_at_once_fault_to_rollback_s,"
           "all_at_once_update_to_halt_s")
REASON = '"automatic (stage 1 of 3): device-001 unhealthy: reported 20 errors (limit 10)"'


def run(size, n, total, detect, healthy="completed", faulty="rolled_back", all_at_once=True):
    aao = f"rolled_back,{size},2.4,15.2" if all_at_once else ",,,"
    return (f"{size},{n},{max(1, size // 10)},{healthy},{total},64.5,65.4,63.4,{faulty},"
            f"{max(1, size // 10)},{size - max(1, size // 10)},{detect},1.0,1.9,14.1,"
            f"0.16,3.53,25.7,30.9,9.33,270.5,{REASON},{aao}")


@pytest.fixture
def results(tmp_path):
    rows = [run(25, 1, 200.0, 1.0), run(10, 1, 190.0, 0.8), run(10, 2, 196.0, 1.2),
            run(10, 3, 193.0, "", faulty="halted", all_at_once=False)]
    (tmp_path / "runs.csv").write_text("\n".join([COLUMNS, *rows]) + "\n")
    (tmp_path / "control_plane.csv").write_text(
        "size,run,service,cpu_avg,cpu_max,mem_avg_mib,mem_max_mib\n"
        "10,1,postgres,5.0,8.5,70.0,73.5\n10,2,postgres,7.0,9.0,72.0,74.0\n"
        "25,1,postgres,9.0,12.0,80.0,85.0\n")
    return tmp_path


@pytest.mark.parametrize("values, expected", [
    (["190", "196", "193"], "193 (190–196)"),         # 100 and over: whole seconds
    (["0.8", "1.2"], "1.0 (0.8–1.2)"),
    (["64.5"], "64.5"),
    (["2", "2", "2"], "2"),                            # counts stay whole numbers
    (["1", "2"], "1.5 (1–2)"),
    (["0.8", "", "x"], "0.8"),                         # missing values are left out
    (["", None], "—"),
])
def test_cell_is_the_mean_with_the_range(measure_report, values, expected):
    assert measure_report.cell(values) == expected


def test_results_are_summarised_per_fleet_size(measure_report, results):
    assert measure_report.main(str(results)) == 0
    text = (results / "results.md").read_text()
    assert "Runs per size: 10 devices: 3, 25 devices: 1." in text
    # Sizes in order, as columns.
    assert "| Measure | 10 devices | 25 devices |" in text
    assert "| Staged rollout of 2.0, start to completed (s) | 193 (190–196) | 200 |" in text
    # A run whose 2.1 rollout never halted has no detection time; the others are averaged.
    assert "| First faulty heartbeat to halt (s) | 1.0 (0.8–1.2) | 1.0 |" in text
    # Staged: 1 of 10 devices exposed; all at once (measured in 2 of the 3 runs): all 10.
    assert "| 10 | 1 | 3 of 3 | 2 of 3 | 1 | 9 | 10 | 10 | 100 |" in text
    assert "| 25 | 2 | 1 of 1 | 1 of 1 | 2 | 23 | 8 | 25 | 100 |" in text
    assert "| All at once: first faulty heartbeat to rollback completed (s) | 2.4 | 2.4 |" in text
    assert "| postgres | 6.0 (5.0–7.0) % · 71.0 (70.0–72.0) MiB | 9.0 % · 80.0 MiB |" in text
    assert text.count("reported 20 errors") == 1     # each halt reason listed once


def test_settings_from_the_run_are_described(measure_report, results):
    (results / "settings.env").write_text("STAGES=1,3,6\nHEALTH_WINDOW_SECONDS=60\nMODE=cloud\n")
    assert measure_report.main(str(results)) == 0
    text = (results / "results.md").read_text()
    assert "(stages 1, 3, 6)" in text and "Control plane: cloud." in text


def test_results_without_the_newer_columns_still_summarise(measure_report, tmp_path):
    old_columns = COLUMNS.split(",all_at_once_state")[0]
    row = run(10, 1, 190.0, 0.8).rsplit(",", 4)[0]
    (tmp_path / "runs.csv").write_text(f"{old_columns}\n{row}\n")
    assert measure_report.main(str(tmp_path)) == 0
    assert "| 10 | 1 | 1 of 1 | 1 of 1 | 1 | 9 | 10 | — | — |" in (tmp_path / "results.md").read_text()


def test_no_runs_is_an_error(measure_report, tmp_path):
    (tmp_path / "runs.csv").write_text(COLUMNS + "\n")
    assert measure_report.main(str(tmp_path)) == 1
    assert not (tmp_path / "results.md").exists()
