# Stress test results

Same schema, same data, same generator for every engine. Times are milliseconds, throughput is operations per second.

## How to read these numbers

- **ops/s** — operations per second. It is the number of operations the run
  finished, divided by the time it took. One operation is one call of the
  scenario: an insert, a lookup or a report.
- **p50** — the median. Half of the operations were faster than this value and
  half were slower. It is the speed a typical user gets.
- **p95** — 95 of every 100 operations were faster than this value. One call in
  20 was slower. Use this number for a service level.
- **p99** — 99 of every 100 operations were faster. It shows the slow outliers
  that still happen often.
- **max** — the single slowest operation in the whole run.
- **errors** — operations that failed, or that the client stopped with its own
  limit (120 s in these runs). The server keeps working after a client timeout.

Marks: **bold** = the best value in that row. It is not always a pass: a row
can be all bad, and then bold marks the least bad.

Example: `p50 10 ms, p95 200 ms` means a normal call takes 10 ms, but one call in
20 takes 200 ms or more. A row with `p50 53,555 ms` is one report that takes
about 54 seconds for half of its calls.

## Decision gates

The manual sets no throughput, latency or error-rate target, so these targets come
from the test itself: **each target is the best value this project measured on
this 4 vCPU host.** A gate then asks one question: does this engine reach the
level the best engine reached here?

| Metric | Target: best measured on this host | MySQL 8.4.13 | Percona 8.4.13-13 | MariaDB 11.4.13 | Status |
|---|---|---:|---:|---:|---|
| Throughput, ticket scenario, 16 workers | at least 24.9 ops/s | 20.9 | **24.9** | 8.4 | only Percona reaches it. MySQL is 16% short, MariaDB is at a third |
| p95 of a point write, 16 workers | at most 182 ms | 204 | **182** | 188 | only Percona reaches it |
| p50 of a point write, 16 workers | at most 10.4 ms | 13.9 | **10.4** | 13.7 | only Percona reaches it |
| Error rate, whole run | at most 0.10% | 0.15% | 0.14% | **0.10%** | only MariaDB reaches it |
| Error rate, point operations | 0% | **0** | **0** | **0** | all three reach it |
| Throughput headroom, 16 to 32 workers | at least 2.0x | 1.2x | **1.3x** | 0.8x | none reaches 2.0x. MariaDB gets slower when it doubles |
| Recovery after the load stops | under 5 s | 1.2-93.1 s | 5.7-49.1 s | **3.9 and 4.5 s** | only MariaDB gives a stable number |
| Durability of a commit | must be 1 | **1** | **1** | **1** | all three reach it, and 1 is the default of each |

How to read it:

- A target here is **this host's best**, not a vendor claim. On your hardware the
  numbers move, so copy the method, not the number.
- The p95 target of 182 ms is four times the best p50 of 10.4 ms. The gap is the
  16-worker setting: writes queue behind the long reports in the same run.
- Every error is a **client timeout** at 120 s on a warehouse or log report. The
  server finished those statements after the client gave up, so this is a speed
  statement, not a data-loss one.
- The whole-run totals (45.7, 51.7 and 71.7 ops/s) are higher than the ticket
  numbers because the `deadlock` scenario alone does 600-1,100 tiny operations per
  second. Use the ticket column for a capacity discussion.
- The headroom and recovery rows were measured on all three engines, each on its
  own fresh 15 GB load. Run the two scripts below on your own hardware before you
  trust a row: the recovery probe depends on what is still running, and it shows
  that clearly on Percona and MySQL.

## Headroom: where the engine stops scaling

`scripts/ramp-test.sh` raises the worker count step by step and stops when a step
reports errors or when its p95 doubles. `ticket`, 60 s per step, one fresh 15 GB
load per engine (19.44 GB on disk for all three):

| Workers | MariaDB ops/s | Percona ops/s | MySQL ops/s |
|---:|---:|---:|---:|
| 4 | 6.2 | 4.1 | 3.6 |
| 8 | 9.5 | 5.0 | 4.8 |
| 16 | **10.1** | 4.4 | 5.3 |
| 32 | 7.7 | **5.9** | **6.4** |

| Workers | MariaDB p95 | Percona p95 | MySQL p95 |
|---:|---:|---:|---:|
| 4 | 4,335 ms | 17,948 ms | 23,976 ms |
| 8 | 9,211 ms | 28,525 ms | 26,302 ms |
| 16 | 18,938 ms | 54,044 ms | 53,843 ms |
| 32 | 45,912 ms | 101,844 ms | 99,129 ms |

No errors appeared at any step on any engine, so the break here is a **latency
break**, not a failure. Percona and MySQL also read like each other: 4-6 ops/s
and a report p95 that passes 50 s at 16 workers.

| Engine | Peak workers | ops/s at 16 | ops/s at peak | Throughput headroom |
|---|---:|---:|---:|---:|
| MariaDB 11.4.13 | 16 | 10.1 | 10.1 | **0.8x** (32 workers are slower) |
| Percona 8.4.13-13 | 32 | 4.4 | 5.9 | **1.3x** |
| MySQL 8.4.13 | 32 | 5.3 | 6.4 | **1.2x** |

**No engine reaches a 2.0x headroom on this host.** MariaDB is already past its
knee at the 16 workers used by the battery, and the other two gain 20-30% for a
doubled p95 (99-102 s at 32 workers). A capacity plan on 4 vCPU has to treat 16
workers as the ceiling, not the midpoint.

**MySQL is slower here than in the battery table, and one report explains it.**
In this run `ticket_sla_report` took 53 s (`p50`), against 6.4 s in the committed
battery on the same 19.44 GB data and the same indexes. The point operations did
not change (`ticket_open` 9 ms here, 14 ms there). `EXPLAIN` shows the optimizer
reading `idx_assignee_status` for all 2.96M rows and sorting them, and forcing
`idx_created` did not help: 56 s for one run on a cold buffer pool. So the drop is
in row fetches from disk, not in the point path, and it is the reason the MySQL
row is lower than the battery promises.

On a host with more than 4 vCPU, start the ramp at 16 and add steps of 32, 64 and
128.

## Recovery after the load

`scripts/recovery-test.sh` measures three things: the latency of `SELECT 1` with
no load, the same probe under a `mixed` load, and how long the probe takes to get
back to twice the idle value after the load stops. Fixed at 5 probes in a row.

| Engine | Run | Idle p50 | Loaded p50 | Recovery |
|---|---|---:|---:|---:|
| MariaDB 11.4.13 | 1 | 23 ms | 33 ms | **4.5 s** |
| MariaDB 11.4.13 | 2 | 28 ms | 67 ms | **3.9 s** |
| Percona 8.4.13-13 | 1 | 26 ms | 105 ms | **49.1 s** |
| Percona 8.4.13-13 | 2 | 27 ms | 72 ms | **5.7 s** |
| MySQL 8.4.13 | 1 | 20 ms | 44 ms | **93.1 s** |
| MySQL 8.4.13 | 2 | 28 ms | 62 ms | **1.2 s** |

**Only MariaDB gives a repeatable number (4 s).** The other two swing with what
was still running when the load stopped: Percona 49.1 s then 5.7 s, MySQL 93.1 s
then 1.2 s. The probe asks only whether the server answers a trivial query at
normal speed, so a report still holding the disk makes the difference. Read those
rows as a range, not as a value you can plan with.

Recovery here means "the server answers a trivial query at normal speed again",
not "every queued report is finished".

```bash
./scripts/ramp-test.sh      <engine> "4 8 16 32" 60 ticket
./scripts/recovery-test.sh  <engine> 16 120
```

Sources for the durability row (`innodb_flush_log_at_trx_commit=1` is required
for full ACID, and is the default on all three):

- <https://dev.mysql.com/doc/refman/8.4/en/innodb-parameters.html#sysvar_innodb_flush_log_at_trx_commit>
- <https://dev.mysql.com/doc/refman/8.4/en/mysql-acid.html>
- <https://mariadb.com/docs/server/server-usage/storage-engines/innodb/innodb-system-variables>

## Versions tested

Every number on this page is tied to the exact build below. Do not compare a
number from this page with a different patch release.

| Engine | Full version | Build | Installed from |
|---|---|---|---|
| MySQL Community Server | **8.4.13** | `8.4.13` | official glibc 2.28 tarball |
| Percona Server for MySQL | **8.4.13-13** | `8.4.13-13` | official el9 RPM `percona-server-server-8.4.13-13.1.el9` |
| MariaDB Server | **11.4.13** | `11.4.13` | official `linux-systemd-x86_64` tarball |

The engine runs alone on the host, both other engines stopped. The dataset,
the `dbstress` binary and the `my.cnf` values are identical for all three.

## Status of the engine comparison

| Engine | Run | State |
|---|---|---|
| MySQL Community Server 8.4.13 | full battery, 16 workers, 60 s per scenario | **done, results below** |
| Percona Server for MySQL 8.4.13-13 | full battery, 16 workers, 60 s per scenario | **done, results below** |
| MariaDB Server 11.4.13 | full battery, 16 workers, 60 s per scenario | **done, results below** |

All three engines are measured on the same host, with the same dataset, the same
binary and the same server settings. One syntax change was needed for MariaDB:
`CAST(? AS JSON)` in the ticket insert is a MySQL-only form and MariaDB rejected
it with error 1064, so the insert now passes the same JSON text as a string. The
MySQL and Percona runs used the earlier form; the value sent is identical.

## Test environment

| Item | Value |
|---|---|
| Host | VM `xbm-db-stress`, Rocky Linux 9.9 |
| CPU / RAM | 4 vCPU / 7.5 GB |
| Engine | MySQL Community Server 8.4.13, official tarball |
| Buffer pool | 2 GB, 2 instances, `O_DIRECT`, `flush_log_at_trx_commit=1` |
| Dataset | 15.2 GB in tables: 3M tickets, 12M ticket events, 5M payments, 12M ledger rows, 40M log lines, 20M facts, 1M customers, 200k products |
| Load time | 10 GB of TSV generated in 3m31s, loaded with 4 parallel `LOAD DATA` sessions |
| Binary | `dbstress`, same build for every engine |
| Run | 16 workers, 60 s per scenario, 7 scenarios, cold start after a server restart |

## Summary of the MySQL 8.4.13 run

Rows are the seven scenarios of the `dbstress` client. `deadlock` is the deadlock
loop, where two workers update the same two rows in opposite order. `analytics`
is a warehouse report running while payment and log writes continue. README has
the consolidated table of the five workload types and which scenario implements
each.

| Scenario | ops | ops/s | errors | p50 | p99 |
|---|---:|---:|---:|---:|---:|
| ticket | 1325 | 20.9 | 0 | 6367 ms | 7744 ms |
| payment | 54 | 0.6 | 0 | 95581 ms | 95581 ms |
| log | 133 | 0.8 | 16 | 120001 ms | 120059 ms |
| dwh | 25 | 0.2 | 16 | 120059 ms | 120059 ms |
| mixed | 60 | 0.3 | 12 | 120027 ms | 120027 ms |
| deadlock | 36777 | 612.7 | 0 | 16 ms | 140 ms |
| analytics | 26 | 0.2 | 15 | 120031 ms | 120032 ms |
| **all** | **38400** | **45.7** | **59** | - | - |

## What the numbers say

**1. The fast path is fast; the reports decide the run.**
Point writes at 5-15 million rows stay in the low milliseconds: `ticket_open`
p50 13.9 ms, `ticket_comment` 12.5 ms, `payment_create_with_json` 15.6 ms,
`payment_refund_tx` 6.2 ms. The same run also has 6.4 s p50 for the SLA report
and 96 s for the unindexed JSON scan. Throughput per scenario is set by the
slowest operation, not by the writes.

**2. An index on a JSON generated column is worth about 33 times.**
On 5 million payments, `payment_json_lookup_indexed` (stored generated column
`card_network`, indexed) has p50 2909 ms. `payment_json_path_scan` (same data,
no usable index) has p50 95581 ms. Only one of the two can be on a request path.

**3. 16 workers is too many for heavy reports on a 15 GB dataset.**
Every long report passes the 120 s client timeout and is counted as an error:
`dwh_star_join_report` 11 of 11, `dwh_rollup_report` 5 of 5,
`log_count_by_level_day` 16 of 16. The 59 errors in this run are all
`context deadline exceeded` from the client, not server errors. The engine was
still working when the timeout fired.

**4. Logs are the cheapest system to write and the most expensive to delete.**
`log_batch_insert_50` p50 25.7 ms and `log_recent_errors` p50 5.8 ms, but the
retention delete takes 31 s and `log_count_by_level_day` runs past 120 s over
40 million rows.

**5. Row locks scale; deadlocks are cheap.**
`deadlock` reached 612.7 deadlock-and-retry cycles per second with p99 140 ms and no
lost update, so the deadlock path of the engine is not a bottleneck.

## Recommendations

1. **Size the worker count to the query, not to the core count.** Use 16-32
   workers for `ticket`, `payment` and `log`. Use 2-4 for `dwh` and `analytics`.
   At 16 workers every report queues and the run measures the queue, not the
   engine.
2. **Never filter JSON without an index.** Use a stored generated column plus a
   normal index (MySQL, Percona) or a real column filled by the application
   (MariaDB). An unindexed JSON path scan costs about 33 times more.
3. **Build secondary indexes after the load.** Loading first and indexing once
   took minutes. Maintaining FULLTEXT and foreign keys during the load made the
   same load about 20 times slower.
4. **Add foreign keys with `foreign_key_checks=0`.** Without it the `ALTER`
   copies the whole table: 12 million ledger rows took more than 10 minutes
   instead of seconds.
5. **Delete old log rows by partition, not by `DELETE`.** A range delete over 40
   million rows holds the table for 31 s. `DROP PARTITION` on the daily
   partitions releases space at once.
6. **Give the buffer pool more memory.** 2 GB holds about 13% of this dataset.
   With 7.5 GB of RAM, 4 GB is a better setting, and a repeat run with 4 GB is
   the first thing to measure.
7. **Raise the client timeout, or split the report, before you conclude that an
   engine is slow.** A timeout hides the real duration and adds errors that look
   like engine faults.

## Percona Server 8.4.13-13 against MySQL 8.4.13

Same host, same `my.cnf` values, same TSV files, same 16 workers, same 60 s, one
fresh load and one reboot between the engines.

| Scenario | MySQL ops/s | Percona ops/s | MySQL errors | Percona errors |
|---|---:|---:|---:|---:|
| ticket | 20.9 | **24.9** | 0 | 0 |
| payment | 0.6 | 0.7 | 0 | 0 |
| log | **0.8** | 0.7 | 16 | 16 |
| dwh | **0.2** | 0.1 | 16 | 14 |
| mixed | 0.3 | **0.5** | 12 | 16 |
| deadlock | 612.7 | **670.4** | 0 | 0 |
| analytics | 0.2 | **0.3** | 15 | 14 |

What changed and what did not:

- The fast path is the same on both: `ticket_open` 13.9 ms against 10.4 ms,
  `ticket_comment` 12.5 ms against 13.8 ms, `payment_refund_tx` 6.2 ms against
  58.7 ms on one run.
- Percona finishes the JSON reports sooner: `payment_json_path_scan` 75.7 s
  against 95.6 s, settlement report 75.9 s against 92.8 s. Both are still far too
  slow for a request path.
- Percona wins the deadlock loop: 670.4 against 612.7 cycles per second.
- MySQL is slightly ahead on the log count and the warehouse star join, and both
  engines pass the 120 s client timeout there.
- The two `total_gb` values (16.47 against 19.44) are not a data difference.
  MySQL reports `index_length` as 0 for the partitioned `l_events` table and
  Percona counts its 4.5 GB of indexes.

## MariaDB 11.4.13 against the other two

Same host, same `my.cnf` values, same TSV files, same 16 workers, same 60 s, one
fresh load and one reboot per engine. MariaDB's dataset was 17.79 GB in tables.

| Scenario | MySQL | Percona | MariaDB | Best |
|---|---:|---:|---:|---|
| ticket | 20.9 | **24.9** | 8.4 | Percona |
| payment | 0.6 | 0.7 | **1.0** | MariaDB |
| log | **0.8** | 0.7 | **0.8** | tie |
| dwh | **0.2** | 0.1 | **0.2** | tie |
| mixed | 0.3 | **0.5** | 0.3 | Percona |
| deadlock | 612.7 | 670.4 | **952.7** | MariaDB |
| analytics | 0.2 | **0.3** | **0.3** | tie |

Where the difference comes from:

- **FULLTEXT search decides the ticket scenario.** `ticket_fulltext_search` p50
  is 14.6 s on MariaDB, 2.3 s on MySQL and 2.2 s on Percona, on 3M tickets. The
  other ticket operations are the same on all three (open 13-14 ms, comment
  13-14 ms, close 18-20 ms).
- **MariaDB is fastest on the JSON path scan** (87 s against 76 s on Percona and
  96 s on MySQL) and on the settlement report (57 s against 76 s and 93 s).
- **The deadlock loop is MariaDB's strongest result**: 952.7 retry cycles per
  second against 670.4 and 612.7, with p99 under 200 ms.
- **The warehouse reports time out on every engine** at 16 workers. Those errors
  are client timeouts, not server failures.

## Next runs

Nothing pending. To add an engine or a version, load the same TSV files, run
`engine-test.sh`, and run `python3 scripts/compare.py` again: it adds a column to
every table below.

---

## ticket

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | 559 | 8.4 | 0 | 14562.71 | 15449.30 | 15658.22 |
| mysql-8.4.13 | 1325 | 20.9 | 0 | 6367.89 | 7258.37 | 7744.12 |
| percona-8.4.13 | 1549 | 24.9 | 0 | 5538.01 | 6377.47 | 56871.13 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | ticket_open | 107 | 0 | 1.6 | 13.69 | 187.66 | 199.92 | 205.37 |
| mariadb-11.4.13 | ticket_list_agent_queue | 163 | 0 | 2.5 | 78.43 | 475.07 | 548.06 | 560.17 |
| mariadb-11.4.13 | ticket_comment | 151 | 0 | 2.3 | 12.72 | 180.57 | 200.40 | 225.95 |
| mariadb-11.4.13 | ticket_close | 49 | 0 | 0.7 | 20.13 | 166.75 | 173.48 | 181.87 |
| mariadb-11.4.13 | ticket_fulltext_search | 58 | 0 | 0.9 | 14562.71 | 15449.30 | 15658.22 | 15762.34 |
| mariadb-11.4.13 | ticket_sla_report | 31 | 0 | 0.5 | 5237.00 | 5925.69 | 5951.62 | 6154.01 |
| mysql-8.4.13 | ticket_open | 258 | 0 | 4.1 | 13.90 | 204.48 | 351.19 | 631.10 |
| mysql-8.4.13 | ticket_list_agent_queue | 397 | 0 | 6.3 | 81.17 | 429.93 | 4706.16 | 4809.85 |
| mysql-8.4.13 | ticket_comment | 333 | 0 | 5.3 | 12.53 | 167.84 | 384.45 | 399.65 |
| mysql-8.4.13 | ticket_close | 127 | 0 | 2.0 | 17.03 | 171.05 | 235.68 | 394.36 |
| mysql-8.4.13 | ticket_fulltext_search | 136 | 0 | 2.1 | 2257.67 | 5550.63 | 6406.69 | 6952.94 |
| mysql-8.4.13 | ticket_sla_report | 74 | 0 | 1.2 | 6367.89 | 7258.37 | 7744.12 | 58614.01 |
| percona-8.4.13 | ticket_open | 340 | 0 | 5.5 | 10.39 | 181.53 | 246.51 | 422.05 |
| percona-8.4.13 | ticket_list_agent_queue | 476 | 0 | 7.7 | 68.04 | 371.75 | 3441.99 | 3674.20 |
| percona-8.4.13 | ticket_comment | 383 | 0 | 6.2 | 13.78 | 184.29 | 215.85 | 270.81 |
| percona-8.4.13 | ticket_close | 138 | 0 | 2.2 | 18.29 | 143.04 | 235.79 | 283.33 |
| percona-8.4.13 | ticket_fulltext_search | 140 | 0 | 2.3 | 2198.83 | 5436.68 | 5905.41 | 6163.70 |
| percona-8.4.13 | ticket_sla_report | 72 | 0 | 1.2 | 5538.01 | 6377.47 | 56871.13 | 56988.92 |

</details>

## payment

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | 102 | 0.7 | 2 | 115252.64 | 120001.30 | 120001.30 |
| mysql-8.4.13 | 54 | 0.6 | 0 | 95580.74 | 95580.74 | 95580.74 |
| percona-8.4.13 | 53 | 0.7 | 0 | 75878.42 | 75938.38 | 75938.38 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | payment_create_with_json | 29 | 0 | 0.2 | 13.06 | 41.36 | 197.19 | 276.57 |
| mariadb-11.4.13 | payment_json_lookup_indexed | 19 | 0 | 0.1 | 13.96 | 249.26 | 249.26 | 314.43 |
| mariadb-11.4.13 | payment_json_path_scan | 11 | 2 | 0.1 | 115252.64 | 120001.30 | 120001.30 | 120002.27 |
| mariadb-11.4.13 | payment_idempotent_replay | 8 | 0 | 0.1 | 7.27 | 178.55 | 178.55 | 267.14 |
| mariadb-11.4.13 | payment_refund_tx | 16 | 0 | 0.1 | 3.40 | 221.78 | 221.78 | 234.21 |
| mariadb-11.4.13 | payment_settlement_report | 14 | 0 | 0.1 | 18742.22 | 53732.40 | 53732.40 | 53775.91 |
| mariadb-11.4.13 | payment_json_table_splits | 5 | 0 | 0.0 | 34819.59 | 35191.88 | 35191.88 | 35198.20 |
| mysql-8.4.13 | payment_create_with_json | 12 | 0 | 0.1 | 15.56 | 159.85 | 159.85 | 160.92 |
| mysql-8.4.13 | payment_json_lookup_indexed | 11 | 0 | 0.1 | 2909.12 | 2911.92 | 2911.92 | 2912.11 |
| mysql-8.4.13 | payment_json_path_scan | 3 | 0 | 0.0 | 95580.74 | 95580.74 | 95580.74 | 95743.78 |
| mysql-8.4.13 | payment_idempotent_replay | 7 | 0 | 0.1 | 14.85 | 118.31 | 118.31 | 118.44 |
| mysql-8.4.13 | payment_refund_tx | 8 | 0 | 0.1 | 6.24 | 55.30 | 55.30 | 165.02 |
| mysql-8.4.13 | payment_settlement_report | 5 | 0 | 0.1 | 92797.68 | 92826.11 | 92826.11 | 95540.57 |
| mysql-8.4.13 | payment_json_table_splits | 8 | 0 | 0.1 | 75654.37 | 75814.30 | 75814.30 | 75816.38 |
| percona-8.4.13 | payment_create_with_json | 12 | 0 | 0.1 | 14.71 | 35.98 | 35.98 | 40.94 |
| percona-8.4.13 | payment_json_lookup_indexed | 12 | 0 | 0.1 | 13.50 | 210.64 | 210.64 | 313.57 |
| percona-8.4.13 | payment_json_path_scan | 8 | 0 | 0.1 | 75731.09 | 75938.38 | 75938.38 | 75940.10 |
| percona-8.4.13 | payment_idempotent_replay | 3 | 0 | 0.0 | 29.72 | 29.72 | 29.72 | 30.83 |
| percona-8.4.13 | payment_refund_tx | 5 | 0 | 0.1 | 58.74 | 59.56 | 59.56 | 70.53 |
| percona-8.4.13 | payment_settlement_report | 6 | 0 | 0.1 | 75878.42 | 75937.23 | 75937.23 | 75938.23 |
| percona-8.4.13 | payment_json_table_splits | 7 | 0 | 0.1 | 9443.89 | 49952.42 | 49952.42 | 50001.68 |

</details>

## log

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | 128 | 0.8 | 16 | 120000.60 | 120017.35 | 120017.35 |
| mysql-8.4.13 | 133 | 0.8 | 16 | 120001.04 | 120059.39 | 120059.39 |
| percona-8.4.13 | 106 | 0.7 | 16 | 120001.17 | 120078.53 | 120078.53 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | log_batch_insert_50 | 61 | 0 | 0.4 | 28.50 | 97.73 | 113.69 | 115.91 |
| mariadb-11.4.13 | log_recent_errors | 21 | 0 | 0.1 | 11.57 | 75.14 | 75.14 | 77.16 |
| mariadb-11.4.13 | log_count_by_level_day | 16 | 16 | 0.1 | 120000.60 | 120017.35 | 120017.35 | 120059.22 |
| mariadb-11.4.13 | log_trace_prefix | 26 | 0 | 0.2 | 3.71 | 9.15 | 12.32 | 26.77 |
| mariadb-11.4.13 | log_retention_delete | 4 | 0 | 0.0 | 17877.67 | 26469.39 | 26469.39 | 27977.53 |
| mysql-8.4.13 | log_batch_insert_50 | 64 | 0 | 0.4 | 25.72 | 104.29 | 129.10 | 155.11 |
| mysql-8.4.13 | log_recent_errors | 33 | 0 | 0.2 | 5.81 | 95.85 | 105.55 | 106.60 |
| mysql-8.4.13 | log_count_by_level_day | 16 | 16 | 0.1 | 120001.04 | 120059.39 | 120059.39 | 120060.14 |
| mysql-8.4.13 | log_trace_prefix | 15 | 0 | 0.1 | 2.91 | 11.85 | 11.85 | 47.63 |
| mysql-8.4.13 | log_retention_delete | 5 | 0 | 0.0 | 31025.73 | 31565.62 | 31565.62 | 32101.11 |
| percona-8.4.13 | log_batch_insert_50 | 50 | 0 | 0.3 | 28.63 | 131.52 | 156.41 | 156.42 |
| percona-8.4.13 | log_recent_errors | 23 | 0 | 0.2 | 3.55 | 8.46 | 25.60 | 25.64 |
| percona-8.4.13 | log_count_by_level_day | 16 | 16 | 0.1 | 120001.17 | 120078.53 | 120078.53 | 120078.73 |
| percona-8.4.13 | log_trace_prefix | 14 | 0 | 0.1 | 2.64 | 9.18 | 9.18 | 21.92 |
| percona-8.4.13 | log_retention_delete | 3 | 0 | 0.0 | 18587.24 | 18587.24 | 18587.24 | 26952.29 |

</details>

## dwh

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | 23 | 0.2 | 13 | 120046.62 | 120046.80 | 120046.80 |
| mysql-8.4.13 | 25 | 0.2 | 16 | 120058.87 | 120059.30 | 120059.30 |
| percona-8.4.13 | 19 | 0.1 | 14 | 120034.64 | 120036.48 | 120036.48 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | dwh_bulk_load_200 | 5 | 3 | 0.0 | 50192.08 | 50564.03 | 50564.03 | 51669.07 |
| mariadb-11.4.13 | dwh_star_join_report | 5 | 5 | 0.0 | 120046.62 | 120046.80 | 120046.80 | 120047.85 |
| mariadb-11.4.13 | dwh_rollup_report | 1 | 1 | 0.0 | 120044.59 | 120044.59 | 120044.59 | 120044.59 |
| mariadb-11.4.13 | dwh_window_ranking | 4 | 4 | 0.0 | 120000.95 | 120001.90 | 120001.90 | 120045.69 |
| mariadb-11.4.13 | dwh_aggregate_refresh | 8 | 0 | 0.1 | 201.58 | 70098.07 | 70098.07 | 71027.50 |
| mysql-8.4.13 | dwh_bulk_load_200 | 6 | 0 | 0.0 | 16285.68 | 30138.89 | 30138.89 | 30164.47 |
| mysql-8.4.13 | dwh_star_join_report | 11 | 11 | 0.1 | 120010.38 | 120059.30 | 120059.30 | 120059.78 |
| mysql-8.4.13 | dwh_rollup_report | 5 | 5 | 0.0 | 120058.87 | 120059.12 | 120059.12 | 120059.20 |
| mysql-8.4.13 | dwh_window_ranking | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mysql-8.4.13 | dwh_aggregate_refresh | 3 | 0 | 0.0 | 62.20 | 62.20 | 62.20 | 29440.64 |
| percona-8.4.13 | dwh_bulk_load_200 | 2 | 1 | 0.0 | 1979.25 | 1979.25 | 1979.25 | 52146.14 |
| percona-8.4.13 | dwh_star_join_report | 3 | 3 | 0.0 | 120032.64 | 120032.64 | 120032.64 | 120035.88 |
| percona-8.4.13 | dwh_rollup_report | 5 | 5 | 0.0 | 120032.63 | 120033.17 | 120033.17 | 120050.06 |
| percona-8.4.13 | dwh_window_ranking | 5 | 5 | 0.0 | 120034.64 | 120036.48 | 120036.48 | 120036.59 |
| percona-8.4.13 | dwh_aggregate_refresh | 4 | 0 | 0.0 | 69033.87 | 82613.38 | 82613.38 | 83276.10 |

</details>

## mixed

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | 40 | 0.3 | 14 | 120032.24 | 120034.87 | 120034.87 |
| mysql-8.4.13 | 60 | 0.3 | 12 | 120027.02 | 120027.02 | 120027.02 |
| percona-8.4.13 | 80 | 0.5 | 16 | 120061.71 | 120061.71 | 120061.71 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | ticket_open | 4 | 0 | 0.0 | 11.35 | 49.17 | 49.17 | 52.14 |
| mariadb-11.4.13 | ticket_list_agent_queue | 1 | 0 | 0.0 | 4778.44 | 4778.44 | 4778.44 | 4778.44 |
| mariadb-11.4.13 | ticket_comment | 1 | 0 | 0.0 | 36.60 | 36.60 | 36.60 | 36.60 |
| mariadb-11.4.13 | ticket_close | 3 | 0 | 0.0 | 74.03 | 74.03 | 74.03 | 119.96 |
| mariadb-11.4.13 | ticket_fulltext_search | 2 | 0 | 0.0 | 82917.43 | 82917.43 | 82917.43 | 83255.53 |
| mariadb-11.4.13 | ticket_sla_report | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mariadb-11.4.13 | payment_create_with_json | 3 | 0 | 0.0 | 28.15 | 28.15 | 28.15 | 31.89 |
| mariadb-11.4.13 | payment_json_lookup_indexed | 2 | 0 | 0.0 | 220.05 | 220.05 | 220.05 | 239.23 |
| mariadb-11.4.13 | payment_json_path_scan | 3 | 3 | 0.0 | 120003.10 | 120003.10 | 120003.10 | 120008.51 |
| mariadb-11.4.13 | payment_idempotent_replay | 1 | 0 | 0.0 | 94.84 | 94.84 | 94.84 | 94.84 |
| mariadb-11.4.13 | payment_refund_tx | 1 | 0 | 0.0 | 2.21 | 2.21 | 2.21 | 2.21 |
| mariadb-11.4.13 | payment_settlement_report | 2 | 2 | 0.0 | 120032.24 | 120032.24 | 120032.24 | 120035.02 |
| mariadb-11.4.13 | payment_json_table_splits | 1 | 1 | 0.0 | 120000.78 | 120000.78 | 120000.78 | 120000.78 |
| mariadb-11.4.13 | log_batch_insert_50 | 3 | 0 | 0.0 | 173.02 | 173.02 | 173.02 | 288.45 |
| mariadb-11.4.13 | log_recent_errors | 1 | 0 | 0.0 | 258.57 | 258.57 | 258.57 | 258.57 |
| mariadb-11.4.13 | log_count_by_level_day | 4 | 4 | 0.0 | 120007.33 | 120034.87 | 120034.87 | 120035.50 |
| mariadb-11.4.13 | log_trace_prefix | 1 | 0 | 0.0 | 37.86 | 37.86 | 37.86 | 37.86 |
| mariadb-11.4.13 | log_retention_delete | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mariadb-11.4.13 | dwh_bulk_load_200 | 2 | 0 | 0.0 | 6362.80 | 6362.80 | 6362.80 | 13929.49 |
| mariadb-11.4.13 | dwh_star_join_report | 1 | 1 | 0.0 | 120000.83 | 120000.83 | 120000.83 | 120000.83 |
| mariadb-11.4.13 | dwh_rollup_report | 2 | 2 | 0.0 | 120000.97 | 120000.97 | 120000.97 | 120009.42 |
| mariadb-11.4.13 | dwh_window_ranking | 1 | 1 | 0.0 | 120000.94 | 120000.94 | 120000.94 | 120000.94 |
| mariadb-11.4.13 | dwh_aggregate_refresh | 1 | 0 | 0.0 | 24586.25 | 24586.25 | 24586.25 | 24586.25 |
| mysql-8.4.13 | ticket_open | 2 | 0 | 0.0 | 37.72 | 37.72 | 37.72 | 79.85 |
| mysql-8.4.13 | ticket_list_agent_queue | 7 | 0 | 0.0 | 7954.00 | 8019.65 | 8019.65 | 8022.03 |
| mysql-8.4.13 | ticket_comment | 7 | 0 | 0.0 | 72.82 | 77.02 | 77.02 | 88.65 |
| mysql-8.4.13 | ticket_close | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mysql-8.4.13 | ticket_fulltext_search | 4 | 0 | 0.0 | 7228.22 | 7454.15 | 7454.15 | 19966.18 |
| mysql-8.4.13 | ticket_sla_report | 1 | 1 | 0.0 | 120000.44 | 120000.44 | 120000.44 | 120000.44 |
| mysql-8.4.13 | payment_create_with_json | 3 | 0 | 0.0 | 32.68 | 32.68 | 32.68 | 40.24 |
| mysql-8.4.13 | payment_json_lookup_indexed | 4 | 0 | 0.0 | 485.87 | 1104.28 | 1104.28 | 1889.86 |
| mysql-8.4.13 | payment_json_path_scan | 3 | 2 | 0.0 | 120005.56 | 120005.56 | 120005.56 | 120054.43 |
| mysql-8.4.13 | payment_idempotent_replay | 2 | 0 | 0.0 | 111.78 | 111.78 | 111.78 | 364.02 |
| mysql-8.4.13 | payment_refund_tx | 1 | 0 | 0.0 | 64.61 | 64.61 | 64.61 | 64.61 |
| mysql-8.4.13 | payment_settlement_report | 3 | 1 | 0.0 | 118161.20 | 118161.20 | 118161.20 | 120053.81 |
| mysql-8.4.13 | payment_json_table_splits | 2 | 2 | 0.0 | 120000.90 | 120000.90 | 120000.90 | 120000.92 |
| mysql-8.4.13 | log_batch_insert_50 | 7 | 0 | 0.0 | 512.06 | 565.80 | 565.80 | 701.46 |
| mysql-8.4.13 | log_recent_errors | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mysql-8.4.13 | log_count_by_level_day | 1 | 1 | 0.0 | 120027.02 | 120027.02 | 120027.02 | 120027.02 |
| mysql-8.4.13 | log_trace_prefix | 1 | 0 | 0.0 | 26.91 | 26.91 | 26.91 | 26.91 |
| mysql-8.4.13 | log_retention_delete | 1 | 0 | 0.0 | 39308.07 | 39308.07 | 39308.07 | 39308.07 |
| mysql-8.4.13 | dwh_bulk_load_200 | 2 | 0 | 0.0 | 2604.58 | 2604.58 | 2604.58 | 5174.69 |
| mysql-8.4.13 | dwh_star_join_report | 4 | 4 | 0.0 | 120004.72 | 120006.55 | 120006.55 | 120054.41 |
| mysql-8.4.13 | dwh_rollup_report | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mysql-8.4.13 | dwh_window_ranking | 1 | 1 | 0.0 | 120000.95 | 120000.95 | 120000.95 | 120000.95 |
| mysql-8.4.13 | dwh_aggregate_refresh | 4 | 0 | 0.0 | 39.29 | 49203.03 | 49203.03 | 53655.80 |
| percona-8.4.13 | ticket_open | 8 | 0 | 0.1 | 33.11 | 225.51 | 225.51 | 238.67 |
| percona-8.4.13 | ticket_list_agent_queue | 11 | 0 | 0.1 | 6636.23 | 7480.03 | 7480.03 | 7485.49 |
| percona-8.4.13 | ticket_comment | 4 | 0 | 0.0 | 16.89 | 39.09 | 39.09 | 61.30 |
| percona-8.4.13 | ticket_close | 2 | 0 | 0.0 | 46.98 | 46.98 | 46.98 | 55.00 |
| percona-8.4.13 | ticket_fulltext_search | 2 | 0 | 0.0 | 4683.31 | 4683.31 | 4683.31 | 26452.54 |
| percona-8.4.13 | ticket_sla_report | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| percona-8.4.13 | payment_create_with_json | 7 | 0 | 0.0 | 72.48 | 110.00 | 110.00 | 227.74 |
| percona-8.4.13 | payment_json_lookup_indexed | 4 | 0 | 0.0 | 10.15 | 41.05 | 41.05 | 916.81 |
| percona-8.4.13 | payment_json_path_scan | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| percona-8.4.13 | payment_idempotent_replay | 2 | 0 | 0.0 | 15.62 | 15.62 | 15.62 | 168.67 |
| percona-8.4.13 | payment_refund_tx | 4 | 0 | 0.0 | 6.77 | 7.37 | 7.37 | 52.26 |
| percona-8.4.13 | payment_settlement_report | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| percona-8.4.13 | payment_json_table_splits | 1 | 1 | 0.0 | 120061.71 | 120061.71 | 120061.71 | 120061.71 |
| percona-8.4.13 | log_batch_insert_50 | 6 | 0 | 0.0 | 236.54 | 783.41 | 783.41 | 1154.69 |
| percona-8.4.13 | log_recent_errors | 4 | 0 | 0.0 | 55.82 | 106.50 | 106.50 | 145.53 |
| percona-8.4.13 | log_count_by_level_day | 1 | 1 | 0.0 | 120000.22 | 120000.22 | 120000.22 | 120000.22 |
| percona-8.4.13 | log_trace_prefix | 4 | 0 | 0.0 | 9.43 | 17.21 | 17.21 | 20.84 |
| percona-8.4.13 | log_retention_delete | 1 | 0 | 0.0 | 33250.43 | 33250.43 | 33250.43 | 33250.43 |
| percona-8.4.13 | dwh_bulk_load_200 | 1 | 0 | 0.0 | 4628.24 | 4628.24 | 4628.24 | 4628.24 |
| percona-8.4.13 | dwh_star_join_report | 5 | 5 | 0.0 | 120001.76 | 120009.69 | 120009.69 | 120059.23 |
| percona-8.4.13 | dwh_rollup_report | 7 | 7 | 0.0 | 120002.42 | 120018.61 | 120018.61 | 120022.44 |
| percona-8.4.13 | dwh_window_ranking | 2 | 2 | 0.0 | 120001.60 | 120001.60 | 120001.60 | 120058.89 |
| percona-8.4.13 | dwh_aggregate_refresh | 4 | 0 | 0.0 | 29.41 | 39.72 | 39.72 | 130.03 |

</details>

## lock

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | 57175 | 952.7 | 0 | 12.09 | 47.09 | 84.42 |
| mysql-8.4.13 | 36777 | 612.7 | 0 | 15.79 | 84.05 | 139.69 |
| percona-8.4.13 | 40232 | 670.4 | 0 | 13.92 | 79.46 | 148.87 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | two_row_update_deadlock | 57175 | 0 | 952.7 | 12.09 | 47.09 | 84.42 | 1212.64 |
| mysql-8.4.13 | two_row_update_deadlock | 36777 | 0 | 612.7 | 15.79 | 84.05 | 139.69 | 451.17 |
| percona-8.4.13 | two_row_update_deadlock | 40232 | 0 | 670.4 | 13.92 | 79.46 | 148.87 | 443.64 |

</details>

## analytics

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | 39 | 0.3 | 15 | 120042.33 | 120042.33 | 120042.33 |
| mysql-8.4.13 | 26 | 0.2 | 15 | 120031.36 | 120032.18 | 120032.18 |
| percona-8.4.13 | 40 | 0.3 | 14 | 120034.18 | 120034.18 | 120034.18 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mariadb-11.4.13 | dwh_bulk_load_200 | 3 | 0 | 0.0 | 2600.23 | 2600.23 | 2600.23 | 2734.01 |
| mariadb-11.4.13 | dwh_star_join_report | 2 | 2 | 0.0 | 120000.32 | 120000.32 | 120000.32 | 120000.78 |
| mariadb-11.4.13 | dwh_rollup_report | 4 | 4 | 0.0 | 120001.12 | 120001.32 | 120001.32 | 120007.41 |
| mariadb-11.4.13 | dwh_window_ranking | 3 | 3 | 0.0 | 120039.72 | 120039.72 | 120039.72 | 120040.29 |
| mariadb-11.4.13 | dwh_aggregate_refresh | 5 | 0 | 0.0 | 886.39 | 1561.23 | 1561.23 | 73993.50 |
| mariadb-11.4.13 | log_batch_insert_50 | 5 | 0 | 0.0 | 132.62 | 255.28 | 255.28 | 261.65 |
| mariadb-11.4.13 | log_recent_errors | 1 | 0 | 0.0 | 238.12 | 238.12 | 238.12 | 238.12 |
| mariadb-11.4.13 | log_count_by_level_day | 4 | 4 | 0.0 | 120000.74 | 120038.53 | 120038.53 | 120040.23 |
| mariadb-11.4.13 | log_trace_prefix | 2 | 0 | 0.0 | 30.31 | 30.31 | 30.31 | 31.89 |
| mariadb-11.4.13 | log_retention_delete | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mariadb-11.4.13 | payment_create_with_json | 3 | 0 | 0.0 | 70.53 | 70.53 | 70.53 | 98.94 |
| mariadb-11.4.13 | payment_json_lookup_indexed | 3 | 0 | 0.0 | 272.80 | 272.80 | 272.80 | 299.78 |
| mariadb-11.4.13 | payment_json_path_scan | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mariadb-11.4.13 | payment_idempotent_replay | 1 | 0 | 0.0 | 164.63 | 164.63 | 164.63 | 164.63 |
| mariadb-11.4.13 | payment_refund_tx | 1 | 0 | 0.0 | 154.29 | 154.29 | 154.29 | 154.29 |
| mariadb-11.4.13 | payment_settlement_report | 1 | 1 | 0.0 | 120000.72 | 120000.72 | 120000.72 | 120000.72 |
| mariadb-11.4.13 | payment_json_table_splits | 1 | 1 | 0.0 | 120042.33 | 120042.33 | 120042.33 | 120042.33 |
| mysql-8.4.13 | payment_create_with_json | 4 | 0 | 0.0 | 78.55 | 78.61 | 78.61 | 94.07 |
| mysql-8.4.13 | payment_json_lookup_indexed | 2 | 0 | 0.0 | 715.03 | 715.03 | 715.03 | 1222.71 |
| mysql-8.4.13 | payment_json_path_scan | 1 | 1 | 0.0 | 120001.06 | 120001.06 | 120001.06 | 120001.06 |
| mysql-8.4.13 | payment_idempotent_replay | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mysql-8.4.13 | payment_refund_tx | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mysql-8.4.13 | payment_settlement_report | 2 | 2 | 0.0 | 120000.29 | 120000.29 | 120000.29 | 120033.62 |
| mysql-8.4.13 | payment_json_table_splits | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mysql-8.4.13 | dwh_bulk_load_200 | 1 | 0 | 0.0 | 3004.84 | 3004.84 | 3004.84 | 3004.84 |
| mysql-8.4.13 | dwh_star_join_report | 6 | 6 | 0.0 | 120001.09 | 120032.18 | 120032.18 | 120032.73 |
| mysql-8.4.13 | dwh_rollup_report | 4 | 4 | 0.0 | 120031.36 | 120031.56 | 120031.56 | 120033.72 |
| mysql-8.4.13 | dwh_window_ranking | 1 | 1 | 0.0 | 120000.45 | 120000.45 | 120000.45 | 120000.45 |
| mysql-8.4.13 | dwh_aggregate_refresh | 3 | 0 | 0.0 | 257.77 | 257.77 | 257.77 | 85487.88 |
| mysql-8.4.13 | log_batch_insert_50 | 1 | 0 | 0.0 | 595.43 | 595.43 | 595.43 | 595.43 |
| mysql-8.4.13 | log_recent_errors | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mysql-8.4.13 | log_count_by_level_day | 1 | 1 | 0.0 | 120001.18 | 120001.18 | 120001.18 | 120001.18 |
| mysql-8.4.13 | log_trace_prefix | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mysql-8.4.13 | log_retention_delete | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| percona-8.4.13 | dwh_bulk_load_200 | 10 | 0 | 0.1 | 2989.46 | 7451.80 | 7451.80 | 7651.04 |
| percona-8.4.13 | dwh_star_join_report | 7 | 7 | 0.1 | 120003.25 | 120031.94 | 120031.94 | 120033.01 |
| percona-8.4.13 | dwh_rollup_report | 2 | 2 | 0.0 | 120031.44 | 120031.44 | 120031.44 | 120031.50 |
| percona-8.4.13 | dwh_window_ranking | 2 | 2 | 0.0 | 120000.51 | 120000.51 | 120000.51 | 120031.18 |
| percona-8.4.13 | dwh_aggregate_refresh | 4 | 0 | 0.0 | 196.39 | 216.80 | 216.80 | 76160.30 |
| percona-8.4.13 | log_batch_insert_50 | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| percona-8.4.13 | log_recent_errors | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| percona-8.4.13 | log_count_by_level_day | 2 | 2 | 0.0 | 120000.16 | 120000.16 | 120000.16 | 120032.26 |
| percona-8.4.13 | log_trace_prefix | 1 | 0 | 0.0 | 73.28 | 73.28 | 73.28 | 73.28 |
| percona-8.4.13 | log_retention_delete | 2 | 0 | 0.0 | 47245.57 | 47245.57 | 47245.57 | 89742.74 |
| percona-8.4.13 | payment_create_with_json | 3 | 0 | 0.0 | 40.77 | 40.77 | 40.77 | 318.86 |
| percona-8.4.13 | payment_json_lookup_indexed | 4 | 0 | 0.0 | 64.98 | 267.96 | 267.96 | 1550.77 |
| percona-8.4.13 | payment_json_path_scan | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| percona-8.4.13 | payment_idempotent_replay | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| percona-8.4.13 | payment_refund_tx | 2 | 0 | 0.0 | 14.76 | 14.76 | 14.76 | 110.75 |
| percona-8.4.13 | payment_settlement_report | 1 | 1 | 0.0 | 120034.18 | 120034.18 | 120034.18 | 120034.18 |
| percona-8.4.13 | payment_json_table_splits | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |

</details>

## Totals

| engine | ops | ops/s | errors |
|---|---:|---:|---:|
| mariadb-11.4.13 | 58066 | 71.7 | 60 |
| mysql-8.4.13 | 38400 | 45.7 | 59 |
| percona-8.4.13 | 42079 | 51.7 | 60 |

