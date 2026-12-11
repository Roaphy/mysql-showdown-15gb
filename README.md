# mysql-showdown-15gb

A load test that looks like real application traffic on a large dataset. It
covers the four systems most teams run on one box: a **ticketing system**, a
**payment service with JSON payloads**, **application logs**, and a **data
warehouse**.

It is also an **engine comparison kit**. The same dataset, the same binary and
the same server settings run against MySQL Community Server, Percona Server for
MySQL and MariaDB Server, so you can compare three engines on one host.

The last run used a **15 GB dataset** with about **93 million rows**. See
[RESULTS.md](RESULTS.md) for the engine numbers and
[PARAMETERS.md](PARAMETERS.md) for the settings to change and the ones to leave
alone, per engine family.

**If you run this on a host, start with [DBA-GUIDE.md](DBA-GUIDE.md).** It has the
install steps, the time budget, the load order, the pitfalls and a checklist for
a repeatable comparison.

### Summary: the engines side by side

Same host, same `my.cnf` values, same 15 GB dataset, same `dbstress` binary,
16 workers, 60 s per scenario, one fresh load and one reboot per engine.

In every table of this project: **bold** = the best value in that row. Bold alone
means "best here", so on a row where every engine fails the target, the bold
value is only the least bad.

| | MySQL Community | Percona Server | MariaDB Server |
|---|---|---|---|
| Version tested | **8.4.13** | **8.4.13-13** | **11.4.13** |
| Install on Rocky 9 | tarball | el9 RPM | tarball + `libxcrypt-compat` |
| `ticket` (ops/s) | 20.9 | **24.9** | 8.4 |
| `payment` (ops/s) | 0.6 | 0.7 | **1.0** |
| `log` (ops/s) | **0.8** | 0.7 | **0.8** |
| `dwh` (ops/s) | **0.2** | 0.1 | **0.2** |
| `mixed` (ops/s) | 0.3 | **0.5** | 0.3 |
| `lock` deadlock loop (cycles/s) | 612.7 | 670.4 | **952.7** |
| `analytics` report plus writes (ops/s) | 0.2 | **0.3** | **0.3** |
| Client timeouts, whole run | 59 | 56 | 60 |

### What each scenario is

One "operation" is not the same amount of work in each row. Compare a row across
the three engines. Do not compare one row with another row.

| Scenario | What the client sends | Workload type | JSON |
|---|---|---|---|
| `ticket` | open a ticket, read an agent queue, add a comment, close a ticket, full text search, SLA report | **OLTP**: short writes and reads, plus one report | the `tags` column |
| `payment` | create a payment with a JSON body, read it through an indexed JSON column, scan a JSON path with no index, replay an idempotency key, refund in one transaction, settlement report, split the JSON array with `JSON_TABLE` | **OLTP with JSON**: short transactions, plus two reports | yes, this scenario exists for JSON |
| `log` | insert 50 lines in one statement, read recent errors, count by level, search a trace id by prefix, delete old lines | write-heavy **OLTP** on a partitioned table | the `ctx` column |
| `dwh` | load 200 fact rows, star join, `ROLLUP`, window ranking, refresh the daily table | **OLAP only**: warehouse queries, no application writes | no |
| `mixed` | 30% `ticket`, 30% `payment`, 20% `log`, 20% `dwh` | **mixed**: mostly OLTP, with a warehouse share | as above |
| `analytics` | 50% `dwh`, 30% `payment`, 20% `log` | **OLAP under OLTP traffic**: a heavy report while writes keep arriving. It answers one question: does a report starve the write path | as above |
| `lock` | two workers update the same two ticket rows in opposite order, so they deadlock on purpose | **contention test**, not a business workload | no |

`dwh` and `analytics` are not the same test. `dwh` is the warehouse alone, with
no application writes. `analytics` mixes the same warehouse operations with live
payment and log traffic, so its rate is lower by design.

`lock` is not a capacity number. Each operation is two single-row updates on the
same two rows, so the engine only hands locks from one worker to the next. 613 to
953 cycles per second and a p50 of 16 ms say how fast that handover is. They say
nothing about how many users the server can serve.

### How each scenario maps to a workload type

The five workload types below come from the workload + data type stress matrix.
Each scenario in this repo is one of them. Use the "What to measure" column as
your pass/fail list, and the "Key parameters" column as the first settings to
change. The numbers are in the headline table at the top of this page.

| Scenario | Workload type | What to measure (pass/fail) | Key parameters to test & tune (MySQL) |
|---|---|---|---|
| `ticket` | Standard & Financial OLTP, plus Read-Heavy / Search (FULLTEXT) | P95 and P99 latency, TPS, lock wait time | connection pool size, isolation level, buffer pool size, FULLTEXT token size |
| `payment` | Standard & Financial OLTP (JSON callbacks) | P95 and P99 latency, TPS, deadlock rate | isolation level, a stored generated column plus an index on the JSON path, commit durability (`innodb_flush_log_at_trx_commit`) |
| `log` | Append-Only / Ingestion (time-partitioned, raw JSON) | sustained rows/s, redo log rate (MB/s), checkpoint stall duration | redo log size (`innodb_redo_log_capacity`), checkpoint intervals, partition granularity, compression |
| `dwh` | OLAP / Batch Integration (wide tables, bulk load) | total elapsed wall-clock time, temp/disk spill rate, sequential I/O throughput | parallelism (2-4 workers, not 16), sort/hash memory (`tmp_table_size`), summary tables refreshed by upsert |
| `mixed` | HTAP / Mixed (live OLTP writes + heavy OLAP/JSON scans) | OLTP P99 degradation %, buffer pool eviction rate | resource limits (cgroups), read-replica routing, buffer pool size |
| `analytics` | HTAP / Mixed (a heavy report while writes keep arriving) | same as `mixed`, plus report latency | same as `mixed` |
| `lock` | Standard & Financial OLTP (contention) | lock/latch wait time, deadlock rate | isolation level, row lock waits, retry logic in the application |

`dwh` and `analytics` are not the same test: `dwh` is the warehouse alone, with
no application writes, and `analytics` mixes the same warehouse operations with
live payment and log traffic, so its rate is lower by design.

**How to read this table.** The differences that matter are on the reports, not
on the fast path: no engine wins on a single-row write or read. Three findings
stand out:

- MariaDB is the fastest on the deadlock loop (952.7 against 670.4) and on
  payments (1.0 against 0.7), where its JSON scan took 87 s against 76 s on
  Percona and 96 s on MySQL.
- MariaDB is far slower on the ticket scenario (8.4 against 20.9 and 24.9) and
  the cause is one operation: `ticket_fulltext_search` p50 is **14.6 s** on
  MariaDB, 2.3 s on MySQL and 2.2 s on Percona. If your project searches text,
  test this on your own data first.
- Every engine passes the 120 s client timeout on the warehouse reports. Those
  errors are client timeouts, not server failures.

**Which setting to look at for your project type:**
[TUNING-BY-WORKLOAD.md](TUNING-BY-WORKLOAD.md) gives one page per workload
(ticketing, payments, logs, warehouse, mixed) with the variable, the value and
the measured reason.

What the runs showed:

- **The fast paths are the same.** `ticket_open` 13.9 ms against 10.4 ms,
  `ticket_comment` 12.5 ms against 13.8 ms, `payment_create_with_json` 15.6 ms
  against 14.7 ms. No engine difference worth a migration.
- **Percona is faster on the JSON reports.** `payment_json_path_scan` takes
  75.7 s on Percona and 95.6 s on MySQL; the settlement report 75.9 s against
  92.8 s. Both are too slow for a request path, so the useful lesson is to index
  the path, not to change engines.
- **An index on a JSON generated column is worth about 6 to 33 times.**
  `payment_json_lookup_indexed` p50 is 13.5 ms on Percona and 2909 ms on MySQL,
  against 75-95 s for the same filter without an index.
- **16 workers is too many for the heavy reports.** They pass the 120 s client
  timeout on both engines. Those errors are client timeouts, not server errors.
- **MariaDB 11.4.13 has not been run yet.** Its column in `RESULTS.md` fills in
  when its folder lands under `reports/`.
- The two `total_gb` values differ (16.47 against 19.44) because MySQL reports
  `index_length` as 0 for the partitioned log table and Percona counts it. The
  rows are the same.

---

## What it covers

| System | Tables | Rows in the 15 GB set | Operations | What it stresses |
|---|---|---|---|---|
| Ticketing | `t_tickets`, `t_ticket_events`, `t_agents` | 3M tickets, 12M events | open, agent queue, comment, close, full text search, SLA report | write transactions, row locks, composite indexes, FULLTEXT |
| Payments | `p_payments`, `p_ledger`, `p_refunds` | 5M payments, 12M ledger rows | create with JSON body, JSON lookup by generated column, JSON path scan, idempotent replay, refund transaction, settlement report, `JSON_TABLE` splits | DECIMAL money, JSON type, generated column, unique key / error 1062, multi-row transactions |
| Logs | `l_events` (range partitioned by day) | 40M lines | batch insert of 50, recent errors, count by level, trace prefix search, retention delete | append-heavy writes, partitions, time range scans |
| Data warehouse | `f_sales`, `d_customer`, `d_product`, `d_date`, `f_sales_daily` | 20M facts, 1M customers, 200k products | star join report, ROLLUP, window ranking, aggregate refresh with upsert | large scans, joins, temp tables, `ON DUPLICATE KEY UPDATE` |

Three more scenarios combine the four above: `mixed`, `analytics` and `lock`.
The table at the top of the page says what each one sends. In `lock`, a deadlock
(error 1213) is the expected result, not a failure.

### Portable SQL for three engines

The schema is written to run on all three engines without edits:

- JSON is read with `JSON_UNQUOTE(JSON_EXTRACT(payload, '$.path'))`, not with the
  `->>` operator, and there is no multi-valued index. MariaDB has neither.
- On MySQL and Percona `p_payments.payload` is the native `JSON` type with a
  stored generated column `card_network` and an index on it.
- On MariaDB the same column is `LONGTEXT` with `CHECK (JSON_VALID(payload))`,
  which is what MariaDB offers instead of a JSON type.
- No engine-specific syntax in the workload, so the same `dbstress` binary
  measures all three.

---

## Reproduce a run

On a test host only. Everything lives in the `stressdb` database.

### 1. Build both binaries

```bash
go build -o dbstress ./cmd/dbstress     # the load generator
go build -o dbseed   ./cmd/dbseed       # the dataset generator
```

### 2. Generate the dataset (TSV, about 10 GB)

```bash
./dbseed -dir /var/tmp/csv \
         -tickets 3000000 -events 12000000 -payments 5000000 \
         -ledger 12000000 -logs 40000000 -facts 20000000 \
         -customers 1000000 -products 200000
```

`dbseed` writes plain TSV. It takes about 3 minutes, which is much faster than
generating the rows inside the database.

### 3. Create the schema, load, then build the indexes

```bash
# MySQL or Percona
ENGINE=mysql   CSV_DIR=/var/tmp/csv PARALLEL=4 ./sql/load-data.sh

# MariaDB
ENGINE=mariadb CSV_DIR=/var/tmp/csv PARALLEL=4 ./sql/load-data.sh
```

`sql/load-data.sh` does four things, in this order, on purpose:

1. Creates the tables **without secondary indexes**.
2. Loads reference rows (agents, calendar, channels).
3. Loads the big tables with **4 parallel `LOAD DATA LOCAL INFILE` sessions**,
   with `foreign_key_checks=0`, `unique_checks=0` and `sql_log_bin=0`.
4. Adds keys, foreign keys, CHECK constraints and the FULLTEXT index
   **afterwards**. Building an index once over a finished table is far cheaper
   than maintaining it for every inserted row.

`sql/01-indexes.sql` starts with `SET foreign_key_checks = 0`, so InnoDB builds
each foreign key in place. Without it, the `ALTER` copies the whole table: at
12 million ledger rows that turns a minute into half an hour.

### 4. Run the battery

```bash
export DSN='stress:Stress2026@tcp(127.0.0.1:3306)/stressdb?parseTime=true&loc=UTC'
./scripts/engine-test.sh mysql-8.4.13 16 60
```

This runs all seven scenarios at 16 workers for 60 seconds each and writes
`reports/mysql-8.4.13/` — one JSON and one text file per scenario, plus
`system.txt` with the server version, cores, memory and table sizes.

### 5. Compare the engines

```bash
python3 scripts/compare.py               # writes RESULTS.md
```

### 6. Test one server parameter at a time

```bash
# as root on the database host; restarts mysqld once per config
ENGINE_DIR=config/params/mysql-8.4.13 WORKERS=8 SECS=40 ./scripts/param-sweep.sh
python3 scripts/param-compare.py mysql-8.4.13
```

Each folder under `config/params/<engine>/` holds `base.cnf` plus one overlay
per parameter value, and a `sweep.tsv` with the official default of every value.
`PARAMETERS.md` has the defaults for 8.4.13, the measured effect, and the
difference between two runs of the same test, which is about 30% on this host.

---

## Fair comparison rules

1. Same host, same `my.cnf`, same core count and memory for every engine.
2. Same dataset, loaded by the same script, from an **empty data directory**.
   Never reuse a data directory across engines.
3. Same `dbstress` binary, same worker count, same duration.
4. One change at a time. Restart the server before a run so the buffer pool
   starts cold.

### Server settings used

```ini
innodb_buffer_pool_size       = 2G
innodb_buffer_pool_instances  = 2
innodb_flush_method           = O_DIRECT
local_infile                  = ON          # needed for LOAD DATA LOCAL
max_connections               = 300
socket                        = /var/lib/mysql/mysql.sock
```

`innodb_flush_log_at_trx_commit` is left at its default of 1, so it is not in
the list: a default value cannot make a run faster. `PARAMETERS.md` lists every
parameter we looked at, its official default in 8.4.13, and which ones the
sweep proved to help.

### How each engine was installed

The host antivirus blocks `.rpm` downloads, so all three engines were installed
from the **official `.tar.xz` tarball** into `/usr/local/mysql`, with a small
systemd unit. The install method is the same for all three, so the comparison
stays fair.

### Versions

| Engine | Version used | Note |
|---|---|---|
| MySQL Community Server | 8.4.13 | LTS release |
| Percona Server for MySQL | 8.4.13-13 | community build, same 8.4 line |
| MariaDB Server | 11.4.13 | MariaDB has **no 8.4 line**; 11.4 is its current LTS |

MySQL and Percona share the 8.4 line, so their numbers are directly comparable.
MariaDB is a different lineage, so compare it as "the MariaDB LTS" and not as
"the same version".

---

## Flags

| Flag | Default | Meaning |
|---|---|---|
| `-dsn` | `root@tcp(127.0.0.1:3306)/stressdb?parseTime=true&loc=UTC` | connection string |
| `-scenario` | `mixed` | `ticket`, `payment`, `log`, `dwh`, `mixed`, `lock`, `analytics`, or `list` |
| `-workers` | `16` | concurrent workers |
| `-duration` | `60s` | run time |
| `-think` | `0` | maximum pause between operations of one worker |
| `-out` | empty | write the result as JSON |
| `-max-p99` | `0` | exit 1 when any p99 is above this |
| `-op-timeout` | `2m` | give up on one operation after this long (a short cap keeps a sweep quick) |

### Choosing worker counts

One box has a fixed number of cores. Heavy warehouse queries take the CPU, so
the operation mix decides the numbers:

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
- A scenario that ends with `context deadline exceeded` means single queries
  ran past the client timeout. On a big dataset this is a real finding, not a
  bug: the report query is too heavy for that worker count.

---

## Layout

```
DBA-GUIDE.md            runbook: install, load, run, read, troubleshoot
RESULTS.md              every engine column, with findings
PARAMETERS.md           what to change and what to leave alone, per engine family
cmd/dbstress/           load generator CLI
cmd/dbseed/             dataset generator (TSV, fast)
internal/bench/         worker pool, latency histogram, result type
internal/workload/      one file per system, plus mixed/lock scenarios
sql/01-schema.sql       MySQL and Percona tables
sql/01-indexes.sql      keys, foreign keys, CHECK, FULLTEXT (after load)
sql/01-schema-mariadb.sql   MariaDB tables (JSON as LONGTEXT + JSON_VALID)
sql/01-indexes-mariadb.sql  MariaDB keys and FULLTEXT
sql/load-data.sh        parallel load + index build
sql/02-seed.sql         small seed (about 2.5M rows) for a quick check
sql/03-reset.sql        drop the database
scripts/engine-test.sh  run all seven scenarios into reports/<name>/
scripts/compare.py      read every report folder, write RESULTS.md
scripts/param-sweep.sh  restart with one parameter overlay, run the short battery
scripts/param-compare.py  delta table of a sweep against its baseline
scripts/ramp-test.sh    raise the worker count step by step until the engine breaks
scripts/recovery-test.sh  time from the end of the load back to idle latency
config/params/<engine>/ base.cnf, one overlay per config, sweep.tsv with defaults
reports/                one folder per engine, reports/params/ per config, and
                        reports/ramp/ and reports/recovery/ for the two new tests
```

## Safety

- It only touches the `stressdb` database.
- `sql/03-reset.sql` drops that database, nothing else.
- Do not point `-dsn` at a production server. The load is real: bulk inserts,
  range deletes and full scans.

## License

MIT, see `LICENSE`.
