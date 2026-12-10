# Stress test results

Same schema, same data, same generator for every engine. Times are milliseconds, throughput is operations per second.

## Status of the engine comparison

| Engine | Run | State |
|---|---|---|
| MySQL Community Server 8.4.13 | full battery, 16 workers, 60 s per scenario | **done, results below** |
| Percona Server for MySQL 8.4.13-13 | - | **not run yet** |
| MariaDB Server 11.4.13 | - | **not run yet** |

Only MySQL has been measured so far. Do not read this page as a three-engine
verdict: it is one column of that table. Percona and MariaDB need the same run
on the same host before you compare engines.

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

## Next runs

Percona Server 8.4.13-13 and MariaDB 11.4.13 use the same host, the same `my.cnf`,
the same TSV files and the same worker count. When their folders appear under
`reports/`, run `python3 scripts/compare.py` again: it adds a column per engine
to every table below.

---

## Raw tables per scenario

## ticket

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | 1325 | 20.9 | 0 | 6367.89 | 7258.37 | 7744.12 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | ticket_open | 258 | 0 | 4.1 | 13.90 | 204.48 | 351.19 | 631.10 |
| mysql-8.4.13 | ticket_list_agent_queue | 397 | 0 | 6.3 | 81.17 | 429.93 | 4706.16 | 4809.85 |
| mysql-8.4.13 | ticket_comment | 333 | 0 | 5.3 | 12.53 | 167.84 | 384.45 | 399.65 |
| mysql-8.4.13 | ticket_close | 127 | 0 | 2.0 | 17.03 | 171.05 | 235.68 | 394.36 |
| mysql-8.4.13 | ticket_fulltext_search | 136 | 0 | 2.1 | 2257.67 | 5550.63 | 6406.69 | 6952.94 |
| mysql-8.4.13 | ticket_sla_report | 74 | 0 | 1.2 | 6367.89 | 7258.37 | 7744.12 | 58614.01 |

</details>

## payment

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | 54 | 0.6 | 0 | 95580.74 | 95580.74 | 95580.74 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | payment_create_with_json | 12 | 0 | 0.1 | 15.56 | 159.85 | 159.85 | 160.92 |
| mysql-8.4.13 | payment_json_lookup_indexed | 11 | 0 | 0.1 | 2909.12 | 2911.92 | 2911.92 | 2912.11 |
| mysql-8.4.13 | payment_json_path_scan | 3 | 0 | 0.0 | 95580.74 | 95580.74 | 95580.74 | 95743.78 |
| mysql-8.4.13 | payment_idempotent_replay | 7 | 0 | 0.1 | 14.85 | 118.31 | 118.31 | 118.44 |
| mysql-8.4.13 | payment_refund_tx | 8 | 0 | 0.1 | 6.24 | 55.30 | 55.30 | 165.02 |
| mysql-8.4.13 | payment_settlement_report | 5 | 0 | 0.1 | 92797.68 | 92826.11 | 92826.11 | 95540.57 |
| mysql-8.4.13 | payment_json_table_splits | 8 | 0 | 0.1 | 75654.37 | 75814.30 | 75814.30 | 75816.38 |

</details>

## log

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | 133 | 0.8 | 16 | 120001.04 | 120059.39 | 120059.39 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | log_batch_insert_50 | 64 | 0 | 0.4 | 25.72 | 104.29 | 129.10 | 155.11 |
| mysql-8.4.13 | log_recent_errors | 33 | 0 | 0.2 | 5.81 | 95.85 | 105.55 | 106.60 |
| mysql-8.4.13 | log_count_by_level_day | 16 | 16 | 0.1 | 120001.04 | 120059.39 | 120059.39 | 120060.14 |
| mysql-8.4.13 | log_trace_prefix | 15 | 0 | 0.1 | 2.91 | 11.85 | 11.85 | 47.63 |
| mysql-8.4.13 | log_retention_delete | 5 | 0 | 0.0 | 31025.73 | 31565.62 | 31565.62 | 32101.11 |

</details>

## dwh

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | 25 | 0.2 | 16 | 120058.87 | 120059.30 | 120059.30 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | dwh_bulk_load_200 | 6 | 0 | 0.0 | 16285.68 | 30138.89 | 30138.89 | 30164.47 |
| mysql-8.4.13 | dwh_star_join_report | 11 | 11 | 0.1 | 120010.38 | 120059.30 | 120059.30 | 120059.78 |
| mysql-8.4.13 | dwh_rollup_report | 5 | 5 | 0.0 | 120058.87 | 120059.12 | 120059.12 | 120059.20 |
| mysql-8.4.13 | dwh_window_ranking | 0 | 0 | 0.0 | 0.00 | 0.00 | 0.00 | 0.00 |
| mysql-8.4.13 | dwh_aggregate_refresh | 3 | 0 | 0.0 | 62.20 | 62.20 | 62.20 | 29440.64 |

</details>

## mixed

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | 60 | 0.3 | 12 | 120027.02 | 120027.02 | 120027.02 |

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

</details>

## lock

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | 36777 | 612.7 | 0 | 15.79 | 84.05 | 139.69 |

<details><summary>per operation</summary>

| engine | operation | count | errors | ops/s | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | two_row_update_deadlock | 36777 | 0 | 612.7 | 15.79 | 84.05 | 139.69 | 451.17 |

</details>

## analytics

| engine | ops | ops/s | errors | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| mysql-8.4.13 | 26 | 0.2 | 15 | 120031.36 | 120032.18 | 120032.18 |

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

</details>

## Totals

| engine | ops | ops/s | errors |
|---|---:|---:|---:|
| mysql-8.4.13 | 38400 | 45.7 | 59 |

