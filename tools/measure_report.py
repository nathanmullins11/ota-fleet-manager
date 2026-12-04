"""Summarise tools/measure.sh results: mean and range per fleet size, as Markdown.

    python3 tools/measure_report.py DIR      # reads DIR/runs.csv and DIR/control_plane.csv,
                                             # writes DIR/results.md and prints it
"""
import csv
import statistics
import sys
from collections import defaultdict
from pathlib import Path

# (column, label) for the main table, in order.
TIMINGS = [
    ("healthy_total_s", "Staged rollout of 2.0, start to completed (s)"),
    ("stage1_s", "Stage 1 (canary) (s)"),
    ("stage2_s", "Stage 2 (s)"),
    ("stage3_s", "Stage 3 (s)"),
    ("fault_detect_s", "First faulty heartbeat to halt (s)"),
    ("rollback_s", "Halt to rollback completed (s)"),
    ("fault_to_rollback_s", "First faulty heartbeat to rollback completed (s)"),
    ("update_to_halt_s", "2.1 rollout start to halt (s)"),
    ("all_at_once_fault_to_rollback_s", "All at once: first faulty heartbeat to rollback completed (s)"),
    ("all_at_once_update_to_halt_s", "All at once: 2.1 rollout start to halt (s)"),
]
RESOURCES = [
    ("device_cpu_avg", "Device CPU, average (% of one core)"),
    ("device_cpu_max", "Device CPU, peak (% of one core)"),
    ("device_mem_avg_mib", "Device memory, average (MiB)"),
    ("device_mem_max_mib", "Device memory, peak (MiB)"),
    ("cp_cpu_avg", "Control plane CPU, all services (% of one core)"),
    ("cp_mem_avg_mib", "Control plane memory, all services (MiB)"),
]


def number(value):
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def cell(values):
    """'mean (min–max)' of the values that are numbers, or '—'."""
    raw = [str(x).strip() for x in values if number(x) is not None]
    nums = [float(x) for x in raw]
    if not nums:
        return "—"
    mean = statistics.mean(nums)

    def fmt(v, is_mean=False):
        if all("." not in x for x in raw):           # counts, such as devices skipped
            return f"{v:.1f}" if is_mean and not v.is_integer() else f"{v:.0f}"
        return f"{v:.1f}" if max(nums) < 100 else f"{v:.0f}"

    if len(nums) == 1 or min(nums) == max(nums):
        return fmt(mean, is_mean=True)
    return f"{fmt(mean, is_mean=True)} ({fmt(min(nums))}–{fmt(max(nums))})"


def exposed(values):
    """A function of the fleet size: mean share of the fleet that received the update, in %."""
    nums = [number(v) for v in values]
    nums = [n for n in nums if n is not None]
    return lambda size: "—" if not nums else f"{100 * statistics.mean(nums) / size:.0f}"


def table(rows_by_size, columns, sizes):
    lines = ["| Measure | " + " | ".join(f"{s} devices" for s in sizes) + " |",
             "| --- |" + " --- |" * len(sizes)]
    for col, label in columns:
        lines.append(f"| {label} | "
                     + " | ".join(cell(r.get(col) for r in rows_by_size[s]) for s in sizes) + " |")
    return lines


def settings(out: Path) -> dict:
    """KEY=VALUE lines from settings.env (written by measure.sh), if present."""
    path = out / "settings.env"
    if not path.exists():
        return {}
    return dict(line.split("=", 1) for line in path.read_text().splitlines() if "=" in line)


def main(directory: str) -> int:
    out = Path(directory)
    cfg = settings(out)
    stages = cfg.get("STAGES", "10%,50%,100%").replace(",", ", ")
    window = cfg.get("HEALTH_WINDOW_SECONDS", "60")
    runs = list(csv.DictReader((out / "runs.csv").open()))
    if not runs:
        print("no runs in runs.csv", file=sys.stderr)
        return 1
    by_size = defaultdict(list)
    for r in runs:
        by_size[int(r["size"])].append(r)
    sizes = sorted(by_size)

    lines = ["# Scale measurements", "",
             f"Runs per size: {', '.join(f'{s} devices: {len(by_size[s])}' for s in sizes)}. "
             f"Each run: a staged rollout of 2.0 (stages {stages}), a staged rollout of faulty 2.1, "
             "and, where measured, faulty 2.1 to every device at once, "
             f"with a {window} s health window and the default health limits. "
             + (f"Control plane: {cfg['MODE']}. " if cfg.get("MODE") else "") +
             "Values are the mean, with the range over the runs in brackets.", ""]

    lines += ["## Outcomes", "",
              "| Fleet | Canary devices | 2.0 rollouts completed | 2.1 rollouts rolled back "
              "| Devices that received 2.1 | Devices skipped | Fleet exposed (%) "
              "| All at once: devices that received 2.1 | All at once: fleet exposed (%) |",
              "| --- | --- | --- | --- | --- | --- | --- | --- | --- |"]
    for s in sizes:
        rs = by_size[s]
        aao = [r for r in rs if r.get("all_at_once_state")]
        lines.append(
            f"| {s} | {cell(r['canary_devices'] for r in rs)} "
            f"| {sum(r['healthy_state'] == 'completed' for r in rs)} of {len(rs)} "
            f"| {sum(r['faulty_state'] == 'rolled_back' for r in rs)} of {len(rs)} "
            f"| {cell(r['faulty_devices_updated'] for r in rs)} "
            f"| {cell(r['faulty_devices_skipped'] for r in rs)} "
            f"| {exposed(r.get('faulty_devices_updated') for r in rs)(s)} "
            f"| {cell(r.get('all_at_once_devices_updated') for r in aao)} "
            f"| {exposed(r.get('all_at_once_devices_updated') for r in aao)(s)} |")
    lines += ["", "## Timings", ""] + table(by_size, TIMINGS, sizes)
    lines += ["", "## Resource use", "",
              "Averaged over each run, from the devices' heartbeats and the stats collector.", ""]
    lines += table(by_size, RESOURCES, sizes)

    cp_path = out / "control_plane.csv"
    if cp_path.exists():
        cp = defaultdict(list)
        for r in csv.DictReader(cp_path.open()):
            cp[(r["service"], int(r["size"]))].append(r)
        services = sorted({svc for svc, _ in cp})
        lines += ["", "## Control plane by service", "",
                  "Average CPU (% of one core) and memory (MiB) over each run.", "",
                  "| Service | " + " | ".join(f"{s} devices" for s in sizes) + " |",
                  "| --- |" + " --- |" * len(sizes)]
        for svc in services:
            cells = []
            for s in sizes:
                rs = cp.get((svc, s), [])
                cells.append(f"{cell(r['cpu_avg'] for r in rs)} % · "
                             f"{cell(r['mem_avg_mib'] for r in rs)} MiB" if rs else "—")
            lines.append(f"| {svc} | " + " | ".join(cells) + " |")

    reasons = sorted({r["halt_reason"] for r in runs if r.get("halt_reason")})
    if reasons:
        lines += ["", "## Halt reasons (2.1)", ""] + [f"- {x}" for x in reasons]

    text = "\n".join(lines) + "\n"
    (out / "results.md").write_text(text)
    print(text)
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    sys.exit(main(sys.argv[1]))
