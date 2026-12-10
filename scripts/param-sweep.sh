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
#   SERVICE     systemd unit to restart, default mysqld (mariadb for MariaDB)
#   CNF         config file the unit reads, default /etc/my.cnf
#   MYSQL       client binary, default mysql
#   MYSQLADMIN  ping binary, default mysqladmin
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
SERVICE=${SERVICE:-mysqld}
CNF=${CNF:-/etc/my.cnf}
MYSQL=${MYSQL:-mysql}
MYSQLADMIN=${MYSQLADMIN:-mysqladmin}
SAVE=/var/tmp/my.cnf.before-sweep

mkdir -p "$OUT"
# If the file on disk came from a sweep that was interrupted, it still holds an
# overlay. Saving it would keep that overlay forever, so save the base instead.
if grep -q 'Base server configuration for the parameter sweep' "$CNF"; then
    cp "$ENGINE_DIR/base.cnf" "$SAVE"
else
    cp "$CNF" "$SAVE"
fi
restore() {
    cp "$SAVE" "$CNF"
    systemctl restart "$SERVICE" || true
    echo "==> restored $CNF"
}
trap restore EXIT

wait_up() {
    for _ in $(seq 1 60); do
        if $MYSQLADMIN ping --silent >/dev/null 2>&1; then return 0; fi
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

    systemctl restart "$SERVICE"
    if ! wait_up; then
        echo "server did not start with $cfg" > "$dir/summary.txt"
        cp "$SAVE" "$CNF"
        continue
    fi

    $MYSQL -e "SELECT VERSION() AS version, @@innodb_buffer_pool_size AS pool,
                     @@innodb_log_buffer_size AS logbuf,
                     @@innodb_flush_log_at_trx_commit AS flush_tx,
                     @@innodb_flush_method AS flush_method,
                     @@innodb_doublewrite AS dblwr, @@log_bin AS log_bin,
                     @@innodb_adaptive_hash_index AS ahash,
                     @@tmp_table_size AS tmp_table;" > "$dir/variables.txt" 2>&1
    # Redo log size has a different variable name per engine
    # (innodb_redo_log_capacity in MySQL 8.4, innodb_log_file_size in MariaDB).
    { $MYSQL -N -e "SELECT @@innodb_redo_log_capacity;" \
          || $MYSQL -N -e "SELECT @@innodb_log_file_size;"; } \
        >> "$dir/variables.txt" 2>&1 || true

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
