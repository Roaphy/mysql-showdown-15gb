#!/usr/bin/env python3
"""Turn reports/params/<engine>/run-*/ into a verdict table for each parameter.

    python3 scripts/param-compare.py [engine]      # default mysql-8.4.13

Layout the sweep writes:

    reports/params/<engine>/run-1/00-baseline/ticket.json
    reports/params/<engine>/run-1/10-pool-4g/ticket.json
    reports/params/<engine>/run-2/00-baseline/ticket.json
    ...

The script averages every config over the runs, and measures the spread of the
same config between runs. That spread is the noise floor of this host. A config
is only called a win when its gain is larger than the spread of the baseline
itself, so a second run cannot be mistaken for a tuning result.
"""

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ENGINE = sys.argv[1] if len(sys.argv) > 1 else "mysql-8.4.13"
BASE = ROOT / "reports" / "params" / ENGINE
MIN_NOISE = 5.0  # per cent; below this a change is never called a win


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


def stats(values: list) -> tuple:
    """mean, spread in per cent (max-min over mean)"""
    if not values:
        return 0.0, 0.0
    mean = sum(values) / len(values)
    if mean <= 0:
        return 0.0, 0.0
    return mean, (max(values) - min(values)) / mean * 100.0


def main() -> int:
    if not BASE.is_dir():
        print(f"no reports in {BASE}", file=sys.stderr)
        return 1
    runs = sorted(p for p in BASE.iterdir() if p.is_dir() and p.name.startswith("run-"))
    if not runs:
        # Old single-run layout: the engine folder holds the configs directly.
        runs = [BASE]
    configs = sorted({p.name for run in runs for p in run.iterdir() if p.is_dir()})
    baseline_name = next((c for c in configs if c.startswith("00-")), None)
    if baseline_name is None:
        print("no baseline folder (a name that starts with 00-)", file=sys.stderr)
        return 1

    # results[config][scenario] = list of ops/s
    results = {}
    errors = {}
    p50 = {}
    for run in runs:
        for cfg in configs:
            folder = run / cfg
            if not folder.is_dir():
                continue
            for scenario, row in load(folder).items():
                results.setdefault(cfg, {}).setdefault(scenario, []).append(
                    row["ops_per_second"]
                )
                errors.setdefault(cfg, {}).setdefault(scenario, []).append(
                    row["total_errors"]
                )
                p50.setdefault(cfg, {}).setdefault(scenario, []).append(
                    row["worst_p50"]
                )

    base = results.get(baseline_name, {})
    if not base:
        print(f"baseline {baseline_name} has no result", file=sys.stderr)
        return 1

    noise = MIN_NOISE
    for scenario, values in base.items():
        _, spread = stats(values)
        noise = max(noise, spread)

    print(f"# Parameter sweep, {ENGINE}\n")
    print(f"Configurations per run: {len(configs)}. Runs: {len(runs)} "
          f"({', '.join(r.name for r in runs)}).\n")
    print(f"Noise floor of this host: **+/-{noise:.0f}%**. A config is only called a"
          " win or a loss when it moves further than that.\n")
    print("| config | scenario | ops/s baseline | ops/s this config | change |"
          " spread between runs | errors | slowest p50 | verdict |")
    print("|---|---|---:|---:|---:|---:|---:|---:|---|")

    for cfg in configs:
        if cfg == baseline_name:
            continue
        for scenario in sorted(results.get(cfg, {})):
            before_mean, before_spread = stats(base.get(scenario, []))
            now_mean, now_spread = stats(results[cfg][scenario])
            if before_mean <= 0:
                continue
            delta = (now_mean / before_mean - 1.0) * 100.0
            if delta >= noise:
                verdict = f"**+{delta:.0f}% over worst case, win**"
            elif delta <= -noise:
                verdict = f"{delta:.0f}%, worse than noise"
            else:
                verdict = "inside noise"
            err = max(errors.get(cfg, {}).get(scenario, [0]))
            slow = max(p50.get(cfg, {}).get(scenario, [0.0]))
            print(f"| {cfg} | {scenario} | {before_mean:.1f} | {now_mean:.1f} |"
                  f" {delta:+.0f}% | {now_spread:.0f}% (baseline {before_spread:.0f}%) |"
                  f" {err} | {slow:.0f} ms | {verdict} |")

    print("\nReading it: the baseline spread is what the same config does twice on this"
          " host. A gain smaller than that is not a tuning result.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
