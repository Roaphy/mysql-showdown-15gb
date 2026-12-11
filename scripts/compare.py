#!/usr/bin/env python3
"""Build RESULTS.md from reports/<engine>/*.json.

    python3 scripts/compare.py

Each report folder is one engine (or one configuration). Every JSON file is the
output of `dbstress -out`, so the columns are the same for all engines.
"""
import json
import os
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
REPORTS = os.path.join(ROOT, "reports")
SCENARIOS = ["ticket", "payment", "log", "dwh", "mixed", "deadlock", "analytics"]

# Written into RESULTS.md so a regenerated page keeps the explanation.
LEGEND = [
    "## How to read these numbers",
    "",
    "- **ops/s** - operations per second: the operations the run finished, divided "
    "by the time it took. One operation is one call of the scenario.",
    "- **p50** - the median. Half of the operations were faster than this value and "
    "half were slower. It is the speed a typical user gets.",
    "- **p95** - 95 of every 100 operations were faster than this value. One call "
    "in 20 was slower. Use this number for a service level.",
    "- **p99** - 99 of every 100 operations were faster. It shows the slow outliers "
    "that still happen often.",
    "- **max** - the single slowest operation in the whole run.",
    "- **errors** - operations that failed, or that the client stopped with its own "
    "limit (120 s in these runs). The server keeps working after a client timeout.",
]


def load(engine):
    out = {}
    for scenario in SCENARIOS:
        path = os.path.join(REPORTS, engine, scenario + ".json")
        if os.path.exists(path):
            with open(path) as handle:
                out[scenario] = json.load(handle)
    return out


def main():
    # reports/params/ holds the parameter sweeps, one folder per engine and run.
    # It is not an engine, and a folder with no scenario JSON is not one either.
    engines = sorted(
        name for name in os.listdir(REPORTS)
        if os.path.isdir(os.path.join(REPORTS, name))
        and name not in ("__pycache__", "params")
        and any(os.path.exists(os.path.join(REPORTS, name, s + ".json"))
                for s in SCENARIOS)
    )
    if not engines:
        sys.exit("no report folders in reports/")
    data = {engine: load(engine) for engine in engines}

    lines = ["# Stress test results", ""]
    lines.append("Same schema, same data, same generator for every engine. "
                 "Times are milliseconds, throughput is operations per second.")
    lines.append("")
    lines.extend(LEGEND)
    lines.append("")

    for scenario in SCENARIOS:
        rows = []
        for engine in engines:
            result = data[engine].get(scenario)
            if not result:
                continue
            rows.append((engine, result))
        if not rows:
            continue
        lines.append("## " + scenario)
        lines.append("")
        lines.append("| engine | ops | ops/s | errors | p50 | p95 | p99 |")
        lines.append("|---|---:|---:|---:|---:|---:|---:|")
        for engine, result in rows:
            lines.append("| {} | {} | {:.1f} | {} | {:.2f} | {:.2f} | {:.2f} |".format(
                engine, result["total_ops"], result["ops_per_second"],
                result["total_errors"], *op_percentiles(result)))
        lines.append("")
        lines.append("<details><summary>per operation</summary>")
        lines.append("")
        lines.append("| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |")
        lines.append("|---|---|---:|---:|---:|---:|---:|---:|---:|")
        for engine, result in rows:
            for op in result["ops"]:
                lines.append("| {} | {} | {} | {} | {:.1f} | {:.2f} | {:.2f} | {:.2f} | {:.2f} |".format(
                    engine, op["name"], op["count"], op["errors"], op["ops_per_second"],
                    op["p50_ms"], op["p95_ms"], op["p99_ms"], op["max_ms"]))
        lines.append("")
        lines.append("</details>")
        lines.append("")

    total = ["## Totals", "", "| engine | ops | ops/s | errors |", "|---|---:|---:|---:|"]
    for engine in engines:
        results = data[engine].values()
        ops = sum(r["total_ops"] for r in results)
        errs = sum(r["total_errors"] for r in results)
        secs = sum(r["duration_seconds"] for r in results)
        total.append("| {} | {} | {:.1f} | {} |".format(
            engine, ops, ops / secs if secs else 0, errs))
    total.append("")
    lines.extend(total)

    path = os.path.join(ROOT, "RESULTS.md")
    with open(path, "w") as handle:
        handle.write("\n".join(lines) + "\n")
    print("wrote", path)


def op_percentiles(result):
    ops = result["ops"]
    if not ops:
        return (0, 0, 0)
    # A scenario total is the worst operation in it, which is what a user feels.
    return (
        max(op["p50_ms"] for op in ops),
        max(op["p95_ms"] for op in ops),
        max(op["p99_ms"] for op in ops),
    )


if __name__ == "__main__":
    main()
