#!/usr/bin/env bash
# Toggle one server parameter at a time and measure what changes.
#
#   sudo ENGINE_DIR=config/params/mysql-8.4.13 ./scripts/param-sweep.sh
#
# For every .cnf file in the engine folder the script:
#   1. writes base.cnf plus that overlay to /etc/my.cnf,
#   2. restarts the server and waits until it answers,
#   3. records the live variables (variables.txt) and the overlay (overlay.cnf),
#   4. runs the scenarios below and writes one JSON per scenario,
#   5. at the end puts the original /etc/my.cnf back and restarts.
#
# A folder that already holds summary.txt is skipped, so a broken run can be
# continued without losing the finished ones.
#
# Environment:
#   ENGINE_DIR  folder with base.cnf and the overlays (required)
#   RUN         repeat number, default 1; reports go to reports/params/<engine>/run-<RUN>
#               so the same sweep can be repeated and the spread measured
#   WORKERS     workers per scenario, default 8
#   SECS        seconds per scenario, default 40
#   OPTO        per-operation timeout, default 60s (keeps a slow report bounded)
#   SCENARIOS   scenarios to run, default "ticket log dwh"
#   DSN         connection string
set -euo pipefail
cd "$(dirname "$0")/.."

ENGINE_DIR=${ENGINE_DIR:?set ENGINE_DIR, for example config/params/mysql-8.4.13}
ENGINE=$(basename "$ENGINE_DIR")
WORKERS=${WORKERS:-8}
SECS=${SECS:-40}
OPTO=${OPTO:-60s}
RUN=${RUN:-1}
SCENARIOS=${SCENARIOS:-"ticket log dwh"}
DSN=${DSN:-stress:Stress2026@tcp(127.0.0.1:3306)/stressdb?parseTime=true&loc=UTC}
OUT="reports/params/$ENGINE/run-$RUN"
CNF=/etc/my.cnf
SAVE=/var/tmp/my.cnf.before-sweep

mkdir -p "$OUT"
cp "$CNF" "$SAVE"
restore() {
    cp "$SAVE" "$CNF"
    systemctl restart mysqld || true
    echo "==> restored $CNF"
}
trap restore EXIT

wait_up() {
    for _ in $(seq 1 60); do
        if mysqladmin ping --silent >/dev/null 2>&1; then return 0; fi
        sleep 2
    done
    return 1
}

for overlay in "$ENGINE_DIR"/*.cnf; do
    cfg=$(basename "$overlay" .cnf)
    # base.cnf is the reference, not an overlay.
    if [ "$cfg" = "base" ]; then continue; fi
    dir="$OUT/$cfg"
    if [ -s "$dir/summary.txt" ] && [ -s "$dir/ticket.json" ]; then
        echo "== $cfg (already done, skipped)"
        continue
    fi
    echo "== $cfg"
    mkdir -p "$dir"
    cp "$overlay" "$dir/overlay.cnf"
    { cat "$ENGINE_DIR/base.cnf"; echo; cat "$overlay"; } > "$CNF"

    systemctl restart mysqld
    if ! wait_up; then
        echo "server did not start with $cfg" > "$dir/summary.txt"
        cp "$SAVE" "$CNF"
        continue
    fi

    mysql -e "SELECT VERSION() AS version, @@innodb_buffer_pool_size AS pool,
                     @@innodb_redo_log_capacity AS redo, @@innodb_log_buffer_size AS logbuf,
                     @@innodb_flush_log_at_trx_commit AS flush_tx,
                     @@innodb_flush_method AS flush_method,
                     @@innodb_doublewrite AS dblwr, @@log_bin AS log_bin,
                     @@innodb_adaptive_hash_index AS ahash,
                     @@tmp_table_size AS tmp_table;" > "$dir/variables.txt" 2>&1

    for scenario in $SCENARIOS; do
        ./dbstress -dsn "$DSN" -scenario "$scenario" -workers "$WORKERS" \
            -duration "${SECS}s" -op-timeout "$OPTO" \
            -out "$dir/$scenario.json" > "$dir/$scenario.txt" 2>&1 || true
    done

    { date -u; echo; echo "workers $WORKERS, ${SECS}s per scenario, op timeout $OPTO";
      echo; echo "overlay:"; cat "$overlay"; } > "$dir/summary.txt"
    echo "   done: $(grep -h '^total' "$dir"/*.txt | tr '\n' ';')"
done

echo "==> sweep finished, reports in $OUT"
