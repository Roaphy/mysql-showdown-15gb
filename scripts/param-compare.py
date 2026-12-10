#!/usr/bin/env python3
"""Turn reports/params/<engine>/*/ into a delta table against the baseline.

    python3 scripts/param-compare.py [engine]      # default mysql-8.4.13

The baseline folder is the one whose name starts with "00-". For every other
folder the script prints, per scenario, the throughput (ops/s), the errors, the
change of throughput in per cent against the baseline, and the p50 of the slowest
operation. A config that is 5% better or worse than the baseline is marked, so a
noise-level change is not read as a win.
"""

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ENGINE = sys.argv[1] if len(sys.argv) > 1 else "mysql-8.4.13"
BASE = ROOT / "reports" / "params" / ENGINE
NOISE = 5.0  # per cent; below this a change is called noise


def load(folder: Path) -> dict:
    """scenario -> {ops_per_second, total_errors, worst_p50}"""
    out = {}
    for path in sorted(folder.glob("*.json")):
        try:
            data = json.loads(path.read_text())
        except json.JSONDecodeError:
            continue
        ops = data.get("ops") or []
        worst = max((o.get("p50_ms", 0.0) for o in ops), default=0.0)
        out[data.get("scenario", path.stem)] = {
            "ops_per_second": data.get("ops_per_second", 0.0),
            "total_errors": data.get("total_errors", 0),
            "worst_p50": worst,
        }
    return out


def main() -> int:
    if not BASE.is_dir():
        print(f"no reports in {BASE}", file=sys.stderr)
        return 1
    folders = sorted(p for p in BASE.iterdir() if p.is_dir())
    baseline_dir = next((p for p in folders if p.name.startswith("00-")), None)
    if baseline_dir is None:
        print("no baseline folder (a name that starts with 00-)", file=sys.stderr)
        return 1
    base = load(baseline_dir)
    if not base:
        print(f"baseline {baseline_dir.name} has no result yet", file=sys.stderr)
        return 1

    rows = []
    for folder in folders:
        if folder == baseline_dir:
            continue
        got = load(folder)
        for scenario, now in sorted(got.items()):
            was = base.get(scenario)
            if not was or was["ops_per_second"] <= 0:
                continue
            delta = (now["ops_per_second"] / was["ops_per_second"] - 1.0) * 100.0
            if delta >= NOISE:
                mark = f"**+{delta:.0f}%**"
            elif delta <= -NOISE:
                mark = f"{delta:.0f}%"
            else:
                mark = "noise"
            rows.append(
                (
                    folder.name,
                    scenario,
                    was["ops_per_second"],
                    was["total_errors"],
                    now["ops_per_second"],
                    now["total_errors"],
                    mark,
                    was["worst_p50"],
                    now["worst_p50"],
                )
            )

    print(f"# Parameter sweep, {ENGINE}\n")
    print(f"Baseline folder: `{baseline_dir.name}`. Noise band: +/-{NOISE:.0f}%.\n")
    print("| config | scenario | ops/s before | errors before | ops/s after | errors after | change | slowest p50 before | slowest p50 after |")
    print("|---|---|---:|---:|---:|---:|---:|---:|---:|")
    for r in rows:
        print(
            f"| {r[0]} | {r[1]} | {r[2]:.1f} | {r[3]} | {r[4]:.1f} | {r[5]} | {r[6]} | {r[7]:.0f} ms | {r[8]:.0f} ms |"
        )
    if not rows:
        print("| - | - | - | - | - | - | - | - | - |")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
