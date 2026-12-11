#!/usr/bin/env bash
# Find the breaking point of one engine: raise the worker count step by step
# and stop when a step reports errors or when its p95 doubles.
#
#   ./scripts/ramp-test.sh mariadb-11.4.13 "4 8 16 32 64" 60 ticket
#
# Report folder: reports/ramp/<name>/ with one JSON and one text log per step,
# plus summary.tsv. The peak step is the last clean one before the break.
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=${1:?usage: ramp-test.sh <report-name> [steps] [seconds] [scenario]}
STEPS=${2:-"4 8 16 32 64"}
SECS=${3:-60}
SCENARIO=${4:-ticket}
OUT=reports/ramp/$NAME
DSN=${DSN:-root@tcp(127.0.0.1:3306)/stressdb?parseTime=true&loc=UTC}
mkdir -p "$OUT"
printf 'workers\tops\tops_per_second\tp50\tp95\terrors\tverdict\n' > "$OUT/summary.tsv"

first_p95=""
peak_workers=0
break_workers=0

for W in $STEPS; do
    echo "===== $W workers, ${SECS}s, $SCENARIO"
    ./dbstress -dsn "$DSN" -scenario "$SCENARIO" -workers "$W" \
        -duration "${SECS}s" -out "$OUT/$W.json" | tee "$OUT/$W.txt"

    read -r OPS RATE P50 P95 ERRS <<EOF
$(python3 - "$OUT/$W.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
ops = r["ops"]
p50 = max(o["p50_ms"] for o in ops)
p95 = max(o["p95_ms"] for o in ops)
print(r["total_ops"], "%.1f" % r["ops_per_second"], "%.1f" % p50, "%.1f" % p95, r["total_errors"])
PY
)
EOF

    if [ -z "$first_p95" ]; then first_p95=$P95; fi
    VERDICT=clean
    if [ "$ERRS" -gt 0 ]; then
        VERDICT="errors"
    elif python3 -c "import sys; sys.exit(0 if float('$P95') > 2 * float('$first_p95') else 1)"; then
        VERDICT="p95 doubled"
    fi
    if [ "$VERDICT" = clean ]; then
        peak_workers=$W
    elif [ "$break_workers" = 0 ]; then
        break_workers=$W
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$W" "$OPS" "$RATE" "$P50" "$P95" "$ERRS" "$VERDICT" \
        >> "$OUT/summary.tsv"
done

echo
echo "==> summary (reports/ramp/$NAME/summary.tsv)"
column -t -s $'\t' "$OUT/summary.tsv" || cat "$OUT/summary.tsv"
echo
if [ "$break_workers" = 0 ]; then
    echo "peak: $peak_workers workers (no break inside the steps you gave)"
else
    echo "peak: $peak_workers workers, breaking point: $break_workers workers"
fi
