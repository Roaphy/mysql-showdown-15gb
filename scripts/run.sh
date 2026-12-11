#!/usr/bin/env bash
# Run every scenario and keep one JSON file per scenario in results/.
#
#   DSN='root@tcp(127.0.0.1:3306)/stressdb?parseTime=true&loc=UTC' \
#   WORKERS=16 SECONDS=60 ./scripts/run.sh
set -euo pipefail
cd "$(dirname "$0")/.."

DSN=${DSN:-root@tcp(127.0.0.1:3306)/stressdb?parseTime=true&loc=UTC}
WORKERS=${WORKERS:-16}
SECONDS_PER_RUN=${SECONDS:-60}
mkdir -p results

for scenario in ticket payment log dwh mixed deadlock analytics; do
    echo
    echo "===== $scenario: $WORKERS workers, ${SECONDS_PER_RUN}s ====="
    ./dbstress -dsn "$DSN" -scenario "$scenario" \
        -workers "$WORKERS" -duration "${SECONDS_PER_RUN}s" \
        -out "results/$scenario-$WORKERS.json"
done

echo
echo "results in results/"
