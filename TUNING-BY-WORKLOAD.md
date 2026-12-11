# Which settings to look at, by project type

This page answers one question: **I run this kind of system, what do I configure
first?**

Rules for this page:

- A setting is listed only if the official default is **different** from the
  value given, or if it is a functional need.
- A setting is only called a gain when the stress test showed it. Where the test
  could not prove a gain, the page says so.
- The measured numbers are on one 4 vCPU, 7.5 GB VM with one virtual disk, on a
  15 GB dataset. That is a small lab host. Treat the values as a starting point,
  then measure on your own hardware.

The defaults themselves are in [PARAMETERS.md](PARAMETERS.md). The engine
numbers are in [RESULTS.md](RESULTS.md). The workload types are defined in
[README.md](README.md) ("The five workload types tested").

| Workload type | Section below |
|---|---|
| Standard & Financial OLTP (normalized + JSON callbacks) | Ticketing and other write-heavy OLTP; Payments, orders, JSON payloads |
| Append-Only / Ingestion (time-partitioned + raw JSON) | Logs and ingest |
| Read-Heavy / Search (FULLTEXT) | inside "Ticketing and other write-heavy OLTP" (FULLTEXT is an index, not a setting) |
| OLAP / Batch Integration (wide tables, bulk load) | Data warehouse and reporting |
| HTAP / Mixed (live OLTP writes + heavy OLAP/JSON scans) | Mixed production traffic |

Marks: **bold** = the best value in that row. Bold on its own only means "best
here".

---

## Start here: the four settings that matter on every project

| Setting | Value | Why | Measured? |
|---|---|---|---|
| `innodb_buffer_pool_size` | 50-70% of RAM on a dedicated host (4 GB on this 7.5 GB VM) | the default is 128 MB, which holds nothing of a 15 GB working set | no gain proven at 40 s, but 128 MB is unusable |
| `innodb_flush_method` | `O_DIRECT` | removes double caching between the OS and InnoDB | yes: `fsync` was slower on two of three scenarios in every run |
| `innodb_flush_log_at_trx_commit` | `1` (the default, keep it) | any other value can lose committed transactions | no: `2` did not repeat its one-run gain |
| `innodb_doublewrite` | `ON` (the default, keep it) | a torn page is unrecoverable without it | no: turning it off was not faster, and it was 40% slower on ticketing |

Everything else in `PARAMETERS.md` either is already the default or did not
survive three runs.

---

## Ticketing and other write-heavy OLTP

What the test does: 3M tickets, 12M events, open/comment/close, agent queue,
full text search, a 30-day SLA report.

| Look at | Value | Reason |
|---|---|---|
| `innodb_buffer_pool_size` | 50-70% of RAM | the working set is the whole ticket table plus its indexes |
| `innodb_buffer_pool_instances` | 2 to 8 for pools above 1 GB | MySQL and Percona only. MariaDB removed the variable |
| `max_connections` | raise only if you need it | 8-32 workers never passed the default 151 |
| FULLTEXT index on the search column | yes | this is an **index you create**, not a server setting. With it, the search took 2.2 s on 3M tickets. See the box below |

### FULLTEXT is an index, not a parameter

There is no switch to turn on. You add an index of type `FULLTEXT` to the table,
and the query must use `MATCH ... AGAINST`:

```sql
-- once, after the data is loaded
ALTER TABLE t_tickets
  ADD FULLTEXT KEY ft_subject_body (subject, body);

-- the query then uses the index
SELECT id, subject FROM t_tickets
 WHERE MATCH (subject, body) AGAINST ('refund' IN BOOLEAN MODE)
 LIMIT 20;
```

Cost: disk space, and a longer index build. In this project the whole index phase
(FULLTEXT included) took 25-40 minutes per engine on 15 GB of data. The search
must be written with `MATCH ... AGAINST`: a query with `LIKE '%refund%'` reads
every row and cannot use the index.

The server settings around it are few, and the default of each is fine:

| Setting | Default | When it matters |
|---|---|---|
| `innodb_ft_min_token_size` | 3 | a search for a 1-2 letter word hits nothing. Raise it if you store long text, never lower it for speed |
| `innodb_ft_enable_stopword` | ON | common words are skipped. Turn it off only if a stopword must be found |
| `ngram_token_size` | 2 | Chinese, Japanese and Korean text needs the ngram parser |

**If you search ticket text, test the engine you plan to use.** On 3M tickets the
same FULLTEXT query took **2.2 s on Percona, 2.3 s on MySQL and 14.6 s on
MariaDB**. Everything else in this scenario is equal on the three engines (open
13-14 ms, comment 13-14 ms, close 18-20 ms). If text search is on your request
path, this one number decides more than any setting on this page.

Do not add: `innodb_adaptive_hash_index=ON` (default is OFF on all three, no
gain) and `innodb_flush_neighbors=1` (default 0 suits SSD).

`innodb_io_capacity` is the one row where the engines do not share a default:
**10000 on MySQL 8.4 and Percona, 200 on MariaDB 11.4**. Copying `200` into a
MySQL file makes it 50 times smaller, and copying `10000` into the MariaDB
equivalent is a real change with no measurement behind it. Leave it where your
build put it.

## Payments, orders, JSON payloads

What the test does: 5M payments with a JSON body, 12M ledger rows, idempotent
replay on a unique key, refund in a transaction, settlement report, `JSON_TABLE`
splits.

| Look at | Value | Reason |
|---|---|---|
| A stored generated column plus a normal index on the JSON path you filter | yes | `payment_json_lookup_indexed` p50 2.9 s against 95.6 s for the same filter with no index on MySQL. Percona: 13.5 s against 75.7 s |
| `transaction_isolation` | leave `REPEATABLE READ` | no test showed a gain from changing it |
| Syntax that works on all three engines | `JSON_UNQUOTE(JSON_EXTRACT(...))` | MariaDB has no `->>` operator and no multi-valued index |
| MariaDB JSON column | `LONGTEXT` with `CHECK (JSON_VALID(payload))` | MariaDB has no JSON type; the index still works |

This is the project type where engine choice showed a real difference: Percona
finished the JSON path scan in 75.7 s where MySQL took 95.6 s. Both are too slow
for a request path, so the index matters more than the engine.

## Logs and ingest

What the test does: 40M log rows, batch insert of 50, recent errors, count by
level per day, trace prefix search, retention delete.

| Look at | Value | Reason |
|---|---|---|
| Daily partitions on the time column | yes | the retention delete took 31 s on the MySQL run; `DROP PARTITION` releases the same rows at once |
| `innodb_redo_log_capacity` (MySQL, Percona) | leave at 100 MB unless you buffer big batches | 4 GB gave no gain larger than the run-to-run difference |
| `innodb_log_file_size` (MariaDB) | the same idea, different name | do not copy the MySQL name into MariaDB |
| `disable_log_bin` (MySQL, Percona) | only when there is no replica and no point-in-time recovery | it broke nothing in the test but it was not faster either |
| `log_bin` (MariaDB) | nothing to set | the binary log is OFF by default in MariaDB 11.4, so there is no line to add and nothing to disable |

`log_count_by_level_day` passed the 120 s client timeout on both engines. That
is a reporting query on a partitioned table, not a write problem: keep it out of
the request path.

**One lead to test, from the MariaDB sweep.** Raising the temp-table limit
(`tmp_table_size` and `max_heap_table_size` from 16 MB to 1 GB) moved the `log`
scenario from 0.6 to 0.9 ops/s on MariaDB, +63% across three runs. That is the
only row of the whole sweep that moved more than the run-to-run difference of
+/-54%, and it is a **lead to test on your own hardware, not a setting to ship**: the log baseline
itself spreads 36% between runs, the scenario ends every config with 8 client
timeouts, and the same overlay did nothing on the `dwh` scenario (0.2 ops/s).
If your ingest runs big `GROUP BY` or sort steps over in-memory temp tables, try
it on the session that runs the query, and keep the value low if RAM is shared.
See [PARAMETERS.md](PARAMETERS.md) for the full MariaDB table.

## Data warehouse and reporting

What the test does: 20M sales facts, star join, ROLLUP, window ranking, upsert of
a daily summary.

| Look at | Value | Reason |
|---|---|---|
| Worker count for reports | 2 to 4, not 16 | at 16 workers every report queues, and the run measures the queue |
| `tmp_table_size`, `max_heap_table_size` | set them on the **session** that runs the report | on MySQL and Percona the global overlay (1 GB) gave no gain on `dwh`, and it costs memory for every session. On MariaDB the same overlay stayed at 0.2 ops/s on `dwh` |
| `temptable_max_ram` (MySQL 8.4, Percona) | leave at 1 GB | it is already the default there |
| `tmp_memory_table_size` (MariaDB only) | 16 MB at the default, and the same session rule as above | MariaDB has no `temptable_max_ram`; this is its in-memory temp-table limit, and `tmp_disk_table_size` (unlimited by default) is the disk side |
| A summary table refreshed by `ON DUPLICATE KEY UPDATE` | yes | the workload refresh took 62 ms median against 120 s for the live join |

Expect `dwh` to read 0.1-0.2 ops/s on a 4 vCPU host with a 2 GB buffer pool on
both engines. Do not buy hardware from that number alone; it is one report.

## Mixed production traffic

`mixed` runs all four systems at once. Percona reached 0.5 ops/s, MySQL 0.3, and
both logged only client timeouts on the heavy reports.

For a real mixed system: **separate the reporting from the transactional host.**
On one 4 vCPU box the long reports take the buffer pool and the CPU from the
writes, and no setting in this sweep fixed that.

---

## What each engine calls the same thing

| Idea | MySQL 8.4 | Percona 8.4 | MariaDB 11.4 |
|---|---|---|---|
| Buffer pool size | `innodb_buffer_pool_size` | `innodb_buffer_pool_size` | `innodb_buffer_pool_size` |
| Buffer pool instances | `innodb_buffer_pool_instances` | `innodb_buffer_pool_instances` | **not available** |
| Redo log size | `innodb_redo_log_capacity` | `innodb_redo_log_capacity` | `innodb_log_file_size` |
| In-memory temp table limit | `temptable_max_ram` (1 GB) | `temptable_max_ram` (1 GB) | `tmp_memory_table_size` (16 MB) |
| I/O capacity default | `innodb_io_capacity` = 10000 | `innodb_io_capacity` = 10000 | `innodb_io_capacity` = 200 |
| JSON type | `JSON` | `JSON` | `LONGTEXT` + `JSON_VALID` check |
| CTE recursion limit | `cte_max_recursion_depth` | `cte_max_recursion_depth` | `max_recursive_iterations` |
| Read the JSON path | `JSON_EXTRACT` | `JSON_EXTRACT` | `JSON_EXTRACT` |

## Where the sweep is weak, and what to do instead

Three full runs of the same configs showed that this host cannot rank
settings: the baseline moved 40% between runs on Percona, and a config measured
24 ops/s in one place and 13 in another with no change at all. MariaDB ran eight
configs instead of nine, and its floor is +/-54%. See
[PARAMETERS.md](PARAMETERS.md) for the raw tables.

So use this page for the **direction** (which variable matters for which
workload), and prove the value on your own host with the battery in
[README.md](README.md).
