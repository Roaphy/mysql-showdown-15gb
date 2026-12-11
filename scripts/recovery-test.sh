#!/usr/bin/env bash
# Time the recovery after a load: how long until the server answers a trivial
# query as fast as it did when idle.
#
#   ./scripts/recovery-test.sh mariadb-11.4.13 16 120
#
# Method:
#   1. probe "SELECT 1" 20 times with no load -> idle baseline (p50)
#   2. start the mixed scenario in the background
#   3. probe 10 times while it runs -> loaded p50
#   4. when the load ends, probe every 200 ms until 5 probes in a row are back
#      inside 2x the idle baseline -> that is the recovery time
#
# Report folder: reports/recovery/<name>/ with baseline.txt, loaded.txt,
# recovery.tsv (time, ms per probe) and summary.txt.
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=${1:?usage: recovery-test.sh <report-name> [workers] [seconds]}
WORKERS=${2:-16}
SECS=${3:-120}
OUT=reports/recovery/$NAME
DSN=${DSN:-root@tcp(127.0.0.1:3306)/stressdb?parseTime=true&loc=UTC}
CAP=300
mkdir -p "$OUT"

probe_ms() {
    local start end
    start=$(date +%s%N)
    mysql -N -e "SELECT 1" >/dev/null
    end=$(date +%s%N)
    echo $(( (end - start) / 1000000 ))
}

echo "==> idle baseline"
for i in $(seq 1 20); do probe_ms; done > "$OUT/baseline.txt"
BASE=$(python3 - "$OUT/baseline.txt" <<'PY'
import statistics, sys
v = [int(x) for x in open(sys.argv[1]) if x.strip()]
print("%.0f" % statistics.median(v))
PY
)
echo "idle p50: ${BASE} ms"

echo "==> load: mixed, $WORKERS workers, ${SECS}s"
./dbstress -dsn "$DSN" -scenario mixed -workers "$WORKERS" -duration "${SECS}s" \
    -out "$OUT/mixed.json" > "$OUT/mixed.txt" &
LOAD_PID=$!

sleep 45
echo "==> probes under load"
for i in $(seq 1 10); do probe_ms; done > "$OUT/loaded.txt"
LOADED=$(python3 - "$OUT/loaded.txt" <<'PY'
import statistics, sys
v = [int(x) for x in open(sys.argv[1]) if x.strip()]
print("%.0f" % statistics.median(v))
PY
)
echo "loaded p50: ${LOADED} ms"

wait "$LOAD_PID"
STOP=$(date +%s%N)
echo "==> load stopped, watching for recovery (limit ${CAP}s)"
printf 'seconds\tprobe_ms\n' > "$OUT/recovery.tsv"

good=0
while :; do
    ms=$(probe_ms)
    now=$(date +%s%N)
    secs=$(python3 -c "print('%.1f' % (($now - $STOP) / 1e9))")
    printf '%s\t%s\n' "$secs" "$ms" >> "$OUT/recovery.tsv"
    if [ "$ms" -le $(( BASE * 2 )) ]; then
        good=$(( good + 1 ))
        [ "$good" -ge 5 ] && break
    else
        good=0
    fi
    if python3 -c "import sys; sys.exit(0 if ($now - $STOP) / 1e9 > $CAP else 1)"; then
        echo "no recovery inside ${CAP}s"
        break
    fi
    sleep 0.2
done

{
    echo "engine: $NAME"
    echo "date: $(date -u)"
    echo "idle p50: ${BASE} ms"
    echo "loaded p50: ${LOADED} ms"
    echo "recovery: ${secs} s (5 probes in a row inside 2x idle)"
} > "$OUT/summary.txt"
cat "$OUT/summary.txt"
