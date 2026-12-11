#!/usr/bin/env bash
# Load the TSV dataset written by dbseed into stressdb.
# Run on the database host as root.
#
#   ENGINE=mysql   CSV_DIR=/var/tmp/csv PARALLEL=4 ./sql/load-data.sh
#   ENGINE=mariadb CSV_DIR=/var/tmp/csv PARALLEL=4 ./sql/load-data.sh
#
# Tables are loaded by separate sessions at the same time: LOAD DATA is single
# threaded per statement, and these tables have no foreign keys until
# 01-indexes.sql runs, so parallel load is safe.
set -euo pipefail
cd "$(dirname "$0")/.."

ENGINE=${ENGINE:-mysql}
CSV_DIR=${CSV_DIR:-/var/tmp/csv}
PARALLEL=${PARALLEL:-4}
SCHEMA=sql/01-schema.sql
INDEXES=sql/01-indexes.sql
if [ "$ENGINE" = "mariadb" ]; then
    SCHEMA=sql/01-schema-mariadb.sql
    INDEXES=sql/01-indexes-mariadb.sql
fi
START=$(date +%s)

MYSQL="mysql --local-infile=1 --default-character-set=utf8mb4"
echo "==> engine $ENGINE, schema $SCHEMA, data $CSV_DIR, parallel $PARALLEL"
$MYSQL < "$SCHEMA"

echo "==> reference rows"
# MariaDB has no cte_max_recursion_depth; it calls the same limit
# max_recursive_iterations, and its default is already high enough.
if [ "$ENGINE" = "mariadb" ]; then
    RECURSION="SET SESSION max_recursive_iterations = 2000;"
else
    RECURSION="SET SESSION cte_max_recursion_depth = 2000;"
fi
$MYSQL stressdb <<SQL
$RECURSION
INSERT IGNORE INTO t_agents (id, name, team, created_at)
WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 200)
SELECT n, CONCAT('Agent ', n),
       ELT(1 + (n % 3), 'support', 'billing', 'platform'),
       NOW() - INTERVAL (n % 730) DAY FROM seq;

INSERT IGNORE INTO d_date (date_key, full_date, year, quarter, month, day, is_weekend)
WITH RECURSIVE seq(n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM seq WHERE n < 1095)
SELECT CAST(DATE_FORMAT(DATE_ADD('2024-01-01', INTERVAL n DAY), '%Y%m%d') AS UNSIGNED),
       DATE_ADD('2024-01-01', INTERVAL n DAY),
       YEAR(DATE_ADD('2024-01-01', INTERVAL n DAY)),
       QUARTER(DATE_ADD('2024-01-01', INTERVAL n DAY)),
       MONTH(DATE_ADD('2024-01-01', INTERVAL n DAY)),
       DAY(DATE_ADD('2024-01-01', INTERVAL n DAY)),
       DAYOFWEEK(DATE_ADD('2024-01-01', INTERVAL n DAY)) IN (1, 7)
FROM seq;

INSERT IGNORE INTO d_channel (channel_key, name) VALUES
 (1,'web'),(2,'mobile'),(3,'partner'),(4,'store'),
 (5,'phone'),(6,'api'),(7,'marketplace'),(8,'other');
SQL

echo "==> bulk load (parallel sessions)"
load_one() {
    local table=$1 file=$2 columns=$3
    local started=$(date +%s)
    $MYSQL stressdb -e "
        SET foreign_key_checks = 0;
        SET unique_checks = 0;
        SET sql_log_bin = 0;
        LOAD DATA LOCAL INFILE '$CSV_DIR/$file'
        INTO TABLE $table
        FIELDS TERMINATED BY '\t' LINES TERMINATED BY '\n'
        ($columns);" > "/var/tmp/ld-$table.log" 2>&1
    echo "    $table done in $(( $(date +%s) - started ))s"
}
pids=""
load_one t_tickets       tickets.tsv  "subject, body, status, priority, requester_id, assignee_id, tags, created_at" &
pids="$pids $!"
load_one d_customer      customers.tsv "customer_key, name, segment, country, signup_date" &
pids="$pids $!"
load_one d_product       products.tsv "product_key, sku, name, category, list_price" &
pids="$pids $!"
load_one p_payments      payments.tsv "idempotency_key, account_id, amount, currency, status, payload, created_at" &
pids="$pids $!"
wait $pids

pids=""
load_one p_ledger        ledger.tsv   "payment_id, entry, amount, created_at" &
pids="$pids $!"
load_one t_ticket_events events.tsv   "ticket_id, actor_id, kind, body, created_at" &
pids="$pids $!"
load_one l_events        logs.tsv     "created_at, level, service, trace_id, message, ctx" &
pids="$pids $!"
load_one f_sales         facts.tsv    "date_key, customer_key, product_key, channel_key, qty, amount, discount, cost, created_at" &
pids="$pids $!"
wait $pids
for f in /var/tmp/ld-*.log; do
    # MariaDB writes a deprecation notice and charset warnings to this log on a
    # clean load, so a non-empty file is not an error. Only a real error stops us.
    if grep -qiE "^ERROR|error [0-9]{4}" "$f"; then
        echo "    error in $f:"; cat "$f"; exit 1
    elif [ -s "$f" ]; then
        echo "    note: $f has messages but no error"
    fi
done

echo "==> indexes (after load, much faster than maintaining them row by row)"
$MYSQL < "$INDEXES"
echo "==> load and index build took $(( $(date +%s) - START ))s"

$MYSQL stressdb -e "ANALYZE TABLE t_tickets, t_ticket_events, p_payments, p_ledger, l_events, d_customer, d_product, f_sales;" >/dev/null

echo "==> dataset size"
$MYSQL -e "SELECT table_name, table_rows,
                  ROUND(data_length/1024/1024) AS data_mb,
                  ROUND(index_length/1024/1024) AS index_mb
             FROM information_schema.tables
            WHERE table_schema = 'stressdb'
            ORDER BY data_length + index_length DESC;
           SELECT ROUND(SUM(data_length + index_length)/1024/1024/1024, 2) AS total_gb
             FROM information_schema.tables WHERE table_schema = 'stressdb';"
