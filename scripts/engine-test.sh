#!/usr/bin/env bash
# Run every scenario against the local server and write one report folder.
#
#   ./scripts/engine-test.sh mysql-8.4.13 16 60
#
# Report folder: reports/<name>/ with one JSON, one text log and system.txt.
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=${1:?usage: engine-test.sh <report-name> [workers] [seconds]}
WORKERS=${2:-16}
SECS=${3:-60}
OUT=reports/$NAME
DSN=${DSN:-root@tcp(127.0.0.1:3306)/stressdb?parseTime=true&loc=UTC}
mkdir -p "$OUT"

echo "==> system record"
{
    date -u
    echo
    mysql -N -e "SELECT VERSION();"
    echo
    echo "cores $(nproc)"
    free -m | sed -n 2p
    echo
    mysql -e "SELECT table_name, table_rows,
                     ROUND(data_length/1024/1024) AS data_mb,
                     ROUND(index_length/1024/1024) AS index_mb
                FROM information_schema.tables
               WHERE table_schema = 'stressdb'
               ORDER BY data_length + index_length DESC;
              SELECT ROUND(SUM(data_length + index_length)/1024/1024/1024, 2) AS total_gb
                FROM information_schema.tables WHERE table_schema = 'stressdb';" 2>&1
    echo
    du -sh /var/lib/mysql /var/lib/mysql-data 2>/dev/null || true
} > "$OUT/system.txt" 2>&1

for scenario in ticket payment log dwh mixed deadlock analytics; do
    echo "===== $scenario ($WORKERS workers, ${SECS}s)"
    ./dbstress -dsn "$DSN" -scenario "$scenario" -workers "$WORKERS" \
        -duration "${SECS}s" -out "$OUT/$scenario.json" | tee "$OUT/$scenario.txt"
done

echo "==> report in $OUT"
