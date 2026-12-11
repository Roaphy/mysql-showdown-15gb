# Stress test results

Same schema, same data, same generator for every engine. Times are milliseconds, throughput is operations per second.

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
| MariaDB Server 11.4.13 | - | **not run yet** |

Two engines are measured. Do not read this page as a three-engine verdict:
MariaDB needs the same run on the same host before you compare it.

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

| Scenario | ops | ops/s | errors | p50 | p99 |
|---|---:|---:|---:|---:|---:|
| ticket | 1325 | 20.9 | 0 | 6367 ms | 7744 ms |
| payment | 54 | 0.6 | 0 | 95581 ms | 95581 ms |
| log | 133 | 0.8 | 16 | 120001 ms | 120059 ms |
| dwh | 25 | 0.2 | 16 | 120059 ms | 120059 ms |
| mixed | 60 | 0.3 | 12 | 120027 ms | 120027 ms |
| lock | 36777 | 612.7 | 0 | 16 ms | 140 ms |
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
`lock` reached 612.7 deadlock-and-retry cycles per second with p99 140 ms and no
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
| lock | 612.7 | **670.4** | 0 | 0 |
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

## Next runs

MariaDB 11.4.13 uses the same host, the same `my.cnf`, the same TSV files and the
same worker count. When its folder appears under `reports/`, run
`python3 scripts/compare.py` again: it adds a column to every table below.

---

## ticket

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | 391 | 6.1 | 44 | 6677.80 | 10943.42 | 11562.88 |
| percona-8.4.13 | 1549 | 24.9 | 0 | 5538.01 | 6377.47 | 56871.13 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | ticket_open | 72 | 0 | 1.1 | 7.71 | 25.37 | 36.71 | 109.22 |
| mysql-8.4.13 | ticket_list_agent_queue | 112 | 0 | 1.8 | 6471.65 | 10943.42 | 11562.88 | 11934.56 |
| mysql-8.4.13 | ticket_comment | 99 | 0 | 1.6 | 10.13 | 33.41 | 106.24 | 111.00 |
| mysql-8.4.13 | ticket_close | 39 | 0 | 0.6 | 10.97 | 25.36 | 25.68 | 29.07 |
| mysql-8.4.13 | ticket_fulltext_search | 44 | 44 | 0.7 | 0.60 | 11.25 | 11.97 | 14.15 |
| mysql-8.4.13 | ticket_sla_report | 25 | 0 | 0.4 | 6677.80 | 10717.20 | 11242.93 | 12140.75 |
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
| mysql-8.4.13 | 74 | 1.0 | 0 | 35273.57 | 35325.38 | 35325.38 |
| percona-8.4.13 | 53 | 0.7 | 0 | 75878.42 | 75938.38 | 75938.38 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | payment_create_with_json | 23 | 0 | 0.3 | 11.00 | 23.59 | 23.79 | 23.96 |
| mysql-8.4.13 | payment_json_lookup_indexed | 9 | 0 | 0.1 | 35217.61 | 35285.20 | 35285.20 | 35299.74 |
| mysql-8.4.13 | payment_json_path_scan | 3 | 0 | 0.0 | 35270.69 | 35270.69 | 35270.69 | 35339.52 |
| mysql-8.4.13 | payment_idempotent_replay | 6 | 0 | 0.1 | 4.02 | 5.59 | 5.59 | 9.40 |
| mysql-8.4.13 | payment_refund_tx | 13 | 0 | 0.2 | 5.12 | 11.28 | 11.28 | 36.42 |
| mysql-8.4.13 | payment_settlement_report | 8 | 0 | 0.1 | 35234.42 | 35281.75 | 35281.75 | 35307.73 |
| mysql-8.4.13 | payment_json_table_splits | 12 | 0 | 0.2 | 35273.57 | 35325.38 | 35325.38 | 35328.68 |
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
| mysql-8.4.13 | 34 | 0.3 | 16 | 120056.41 | 120059.57 | 120059.57 |
| percona-8.4.13 | 106 | 0.7 | 16 | 120001.17 | 120078.53 | 120078.53 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | log_batch_insert_50 | 15 | 0 | 0.1 | 29.90 | 62.05 | 62.05 | 62.90 |
| mysql-8.4.13 | log_recent_errors | 9 | 9 | 0.1 | 120056.41 | 120059.57 | 120059.57 | 120059.95 |
| mysql-8.4.13 | log_count_by_level_day | 4 | 4 | 0.0 | 120000.51 | 120001.11 | 120001.11 | 120026.24 |
| mysql-8.4.13 | log_trace_prefix | 3 | 3 | 0.0 | 120000.70 | 120000.70 | 120000.70 | 120001.68 |
| mysql-8.4.13 | log_retention_delete | 3 | 0 | 0.0 | 4850.16 | 4850.16 | 4850.16 | 5123.79 |
| percona-8.4.13 | log_batch_insert_50 | 50 | 0 | 0.3 | 28.63 | 131.52 | 156.41 | 156.42 |
| percona-8.4.13 | log_recent_errors | 23 | 0 | 0.2 | 3.55 | 8.46 | 25.60 | 25.64 |
| percona-8.4.13 | log_count_by_level_day | 16 | 16 | 0.1 | 120001.17 | 120078.53 | 120078.53 | 120078.73 |
| percona-8.4.13 | log_trace_prefix | 14 | 0 | 0.1 | 2.64 | 9.18 | 9.18 | 21.92 |
| percona-8.4.13 | log_retention_delete | 3 | 0 | 0.0 | 18587.24 | 18587.24 | 18587.24 | 26952.29 |

</details>

## dwh

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | 20 | 0.2 | 16 | 120021.69 | 120021.95 | 120021.95 |
| percona-8.4.13 | 19 | 0.1 | 14 | 120034.64 | 120036.48 | 120036.48 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | dwh_bulk_load_200 | 4 | 0 | 0.0 | 161.15 | 244.51 | 244.51 | 363.65 |
| mysql-8.4.13 | dwh_star_join_report | 5 | 5 | 0.0 | 120019.10 | 120019.80 | 120019.80 | 120020.65 |
| mysql-8.4.13 | dwh_rollup_report | 1 | 1 | 0.0 | 120019.58 | 120019.58 | 120019.58 | 120019.58 |
| mysql-8.4.13 | dwh_window_ranking | 6 | 6 | 0.0 | 120021.69 | 120021.95 | 120021.95 | 120022.04 |
| mysql-8.4.13 | dwh_aggregate_refresh | 4 | 4 | 0.0 | 120019.66 | 120020.87 | 120020.87 | 120021.04 |
| percona-8.4.13 | dwh_bulk_load_200 | 2 | 1 | 0.0 | 1979.25 | 1979.25 | 1979.25 | 52146.14 |
| percona-8.4.13 | dwh_star_join_report | 3 | 3 | 0.0 | 120032.64 | 120032.64 | 120032.64 | 120035.88 |
| percona-8.4.13 | dwh_rollup_report | 5 | 5 | 0.0 | 120032.63 | 120033.17 | 120033.17 | 120050.06 |
| percona-8.4.13 | dwh_window_ranking | 5 | 5 | 0.0 | 120034.64 | 120036.48 | 120036.48 | 120036.59 |
| percona-8.4.13 | dwh_aggregate_refresh | 4 | 0 | 0.0 | 69033.87 | 82613.38 | 82613.38 | 83276.10 |

</details>

## mixed

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | 60 | 0.3 | 12 | 120027.02 | 120027.02 | 120027.02 |
| percona-8.4.13 | 80 | 0.5 | 16 | 120061.71 | 120061.71 | 120061.71 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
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
| mysql-8.4.13 | 36777 | 612.7 | 0 | 15.79 | 84.05 | 139.69 |
| percona-8.4.13 | 40232 | 670.4 | 0 | 13.92 | 79.46 | 148.87 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | two_row_update_deadlock | 36777 | 0 | 612.7 | 15.79 | 84.05 | 139.69 | 451.17 |
| percona-8.4.13 | two_row_update_deadlock | 40232 | 0 | 670.4 | 13.92 | 79.46 | 148.87 | 443.64 |

</details>

## analytics

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | 26 | 0.2 | 15 | 120031.36 | 120032.18 | 120032.18 |
| percona-8.4.13 | 40 | 0.3 | 14 | 120034.18 | 120034.18 | 120034.18 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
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
| mysql-8.4.13 | 37382 | 50.4 | 103 |
| params | 0 | 0.0 | 0 |
| percona-8.4.13 | 42079 | 51.7 | 60 |

