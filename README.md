# db-stress-suite

A load test for MySQL 8.0 that looks like real application traffic. It covers the
four systems most teams run on one box: a **ticketing system**, a **payment
service with JSON payloads**, **application logs**, and a **data warehouse**.
Every table is seeded above 100,000 rows, so plans, caches and indexes behave
like they do in production, not on an empty test table.

The generator is one Go binary with no runtime dependencies. It measures
throughput, errors and p50/p95/p99 latency for each operation, and writes the
result as JSON so you can compare two runs.

---

## What it covers

| System | Tables | Rows seeded | Operations | What it stresses |
|---|---|---|---|---|
| Ticketing | `t_tickets`, `t_ticket_events`, `t_agents` | 250,000 tickets, 400,000 events | open, agent queue, comment, close, full text search, SLA report | write transactions, row locks on hot rows, composite indexes, FULLTEXT |
| Payments | `p_payments`, `p_ledger`, `p_refunds` | 250,000 payments, 500,000 ledger rows | create with JSON body, JSON lookup by indexed field, JSON path scan, idempotent replay, refund transaction, settlement report, JSON_TABLE splits | DECIMAL money, JSON type, generated column, unique key / error 1062, multi-row transactions |
| Logs | `l_events` (range partitioned by day) | 500,000 lines | batch insert of 50, recent errors, count by level, trace prefix search, retention delete | append-heavy writes, partitions, time range scans |
| Data warehouse | `f_sales`, `d_customer`, `d_product`, `d_date`, `f_sales_daily` | 600,000 facts, 100,000 customers, 20,000 products | bulk load, star join report, ROLLUP, window ranking, aggregate refresh with upsert | large scans, joins, temp tables, `ON DUPLICATE KEY UPDATE` |

Extra scenarios:

- `mixed` — production mix: 30% ticketing, 30% payments, 20% logs, 20% warehouse.
- `analytics` — one heavy warehouse report against a stream of writes, to show
  whether reporting starves the transactional path.
- `lock` — two workers update the same two rows in opposite order and deadlock on
  purpose. A deadlock (error 1213) is the expected result, not a failure.

### JSON in payments, and why the type matters

`p_payments.payload` is the MySQL **JSON** type, not `TEXT`:

- MySQL validates the document on write and stores it in a binary form, so a
  read is parsed, not re-parsed by the client.
- `CHECK (JSON_SCHEMA_VALID(...))` rejects a payment without `method` or `card`.
- `card_network` is a **STORED generated column** over `payload->>'$.card.network'`
  with an index. This is how you filter on JSON at speed; `payment_json_lookup_indexed`
  uses it.
- `idx_payload_tags` is a **multi-valued index** over `payload->'$.tags'`.
- `payment_json_path_scan` filters a JSON path with no index on purpose. Compare
  its latency with the indexed lookup and you get the real cost of an unplanned
  JSON query.
- `payment_json_table_splits` uses `JSON_TABLE` to turn the `splits` array into
  rows, which is how multi-currency payments are reported.

---

## Quick start

On a test host only. The suite creates and fills the `stressdb` database.

```bash
# 1. schema and data (about 10 minutes on a 4 vCPU VM, needs MySQL root)
mysql -u root < sql/01-schema.sql
mysql -u root < sql/02-seed.sql

# 2. build
go build -o dbstress ./cmd/dbstress

# 3. one scenario, 16 workers, 60 seconds
./dbstress -dsn 'root@tcp(127.0.0.1:3306)/stressdb?parseTime=true&loc=UTC' \
           -scenario mixed -workers 16 -duration 60s

# 4. keep the numbers
./dbstress -scenario payment -workers 32 -duration 120s -out payment-32w.json

# 5. fail the job when latency is too high
./dbstress -scenario ticket -workers 16 -duration 60s -max-p99 250ms
```

`scripts/setup.sh` does steps 1 and 2. `scripts/run.sh` runs every scenario and
keeps one JSON file per scenario.

### Flags

| Flag | Default | Meaning |
|---|---|---|
| `-dsn` | `root@tcp(127.0.0.1:3306)/stressdb?parseTime=true&loc=UTC` | MySQL connection string |
| `-scenario` | `mixed` | `ticket`, `payment`, `log`, `dwh`, `mixed`, `lock`, `analytics`, or `list` |
| `-workers` | `16` | concurrent workers |
| `-duration` | `60s` | run time |
| `-think` | `0` | maximum pause between operations of one worker |
| `-out` | empty | write the result as JSON |
| `-max-p99` | `0` | exit 1 when any p99 is above this |

### Output

Real output: 8 workers, 8 seconds, 4 vCPU / 8 GB VM, MySQL 8.0.46.

```
mysql 8.0.46   database stressdb
scenario ticketing   workers 8   duration 8s

              operation  count  errors  ops/s        p50        p95         p99        max
            ticket_open    141       0   17.3     11.76ms    35.53ms    54.61ms   885.84ms
 ticket_list_agent_queue    187       0   22.9     13.21ms    40.37ms    76.49ms    84.65ms
         ticket_comment    183       0   22.4     12.31ms    34.90ms    74.31ms   870.34ms
           ticket_close     75       0    9.2     13.02ms    30.69ms    36.82ms    50.53ms
 ticket_fulltext_search     67       0    8.2    187.81ms   957.52ms  1155.16ms  1489.84ms
      ticket_sla_report     41       0    5.0    639.12ms  1181.68ms  1212.57ms  6772.77ms

total 694 operations in 8.2s = 85.1 ops/s, 0 errors
```

The slow rows are the point: `ticket_fulltext_search` scans a FULLTEXT index and
`ticket_sla_report` aggregates 30 days of tickets. Both show what one report does
to the other operations on the same box.

### Choosing worker counts

One box has a fixed number of cores. Heavy warehouse queries (10-15 s each) take
the CPU, so the operation mix decides the numbers:

- `payment`, `log`, `ticket`: 16-32 workers.
- `dwh`, `analytics`: 2-4 workers. More workers only add queue time.
- `lock`: any count; it is a deadlock probe, not a throughput test.

---

## Reading the result

- **ops/s per operation** shows which part of the system saturates first.
- **p99** is the latency your slowest users see. A p99 far above p50 means lock
  waits, scans or disk stalls.
- **errors** should be zero except in `lock` (deadlocks are the goal) and
  `payment_idempotent_replay` (error 1062 is caught and counted as success).
- Compare runs with the same seed and the same row counts. Change one thing at a
  time: a buffer pool size, an index, a connection limit.

Useful pairs to compare:

| Change | Watch |
|---|---|
| buffer pool size | `payment_json_path_scan`, `dwh_star_join_report` |
| index on a JSON generated column | `payment_json_lookup_indexed` |
| more workers | p99 of every write operation |
| `analytics` vs `mixed` | write latency under report load |

---

## Layout

```
cmd/dbstress/          CLI
internal/bench/        worker pool, latency histogram, result type
internal/workload/     one file per system, plus mixed/lock scenarios
sql/01-schema.sql      tables, indexes, JSON checks, partitions
sql/02-seed.sql        over 100k rows per system (about 2.5M rows total)
sql/03-reset.sql       drop the database
scripts/               setup and a full battery of runs
```

## Safety

- It only touches the `stressdb` database.
- `sql/03-reset.sql` drops that database, nothing else.
- Do not point `-dsn` at a production server. The load is real: bulk inserts,
  range deletes and full scans.

## License

MIT, see `LICENSE`.
