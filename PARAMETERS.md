# Server parameters: what to change, and what to leave alone

Two engine families are tested here, and they need two sections:

- **MySQL 8.4 and Percona 8.4** use the same variables with the same defaults,
  so one server file and one set of advice covers both.
- **MariaDB 11.4** uses the same ideas with different names and different
  defaults, so it has its own section.

The rule on this page: a setting is worth changing only when its value is **not**
the default. A value that is already the default cannot give a gain, so it stays
where the build put it. The full table below gives the 8.4 default next to every
performance setting, so you can see at a glance which lines are worth adding.

Marks: **bold** = the best value in that row.

The workload types are defined in [README.md](README.md) ("The five workload
types tested"); the settings below are grouped by engine family, and
[TUNING-BY-WORKLOAD.md](TUNING-BY-WORKLOAD.md) maps each setting to its
workload type.

---

## MySQL 8.4 and Percona 8.4

Percona Server for MySQL is built from the same 8.4 code as MySQL Community, so
it has the same variable names and the same defaults. The two builds answered the
same on every setting we checked, and the same `/etc/my.cnf` runs on both.

### Change this one

| Setting | Value | Why |
|---|---|---|
| `innodb_buffer_pool_size` | 50-70% of RAM on a dedicated host (4 GB on our 7.5 GB VM) | the default is **128 MB**, which cannot hold any part of a 15 GB working set. This is the one default that is clearly too small. Decide the size from your hot data: run `SHOW GLOBAL STATUS LIKE 'Innodb_buffer_pool_read%';` and compare `..._reads` with `..._read_requests`. Many disk reads mean the pool is too small |

`innodb_flush_method` is **already** `O_DIRECT` in 8.4 on Linux when the file
system supports it, so there is no line to add. Check it before you copy an old
guide:

```bash
mysqld --no-defaults --verbose --help | grep '^innodb-flush-method'
```

Two settings give real speed and cost real safety. They are **not** recommended,
and the stress test did not show a gain from either:

- `innodb_flush_log_at_trx_commit=2`: can lose up to one second of committed
  transactions on a crash. Our three runs did not repeat the win it showed once.
- `innodb_doublewrite=OFF`: a torn page becomes unrecoverable. It was 40%
  slower on ticketing in our runs.

### After the test: read these counters first

Run these two statements on the server that did the work. The table below maps
each number to the setting that controls it.

```sql
SHOW GLOBAL STATUS WHERE Variable_name IN (
  'Innodb_buffer_pool_reads','Innodb_buffer_pool_read_requests',
  'Innodb_buffer_pool_wait_free','Innodb_log_waits',
  'Innodb_os_log_written','Innodb_data_reads','Innodb_data_writes',
  'Innodb_row_lock_waits','Innodb_row_lock_time_avg','Innodb_deadlocks',
  'Created_tmp_tables','Created_tmp_disk_tables',
  'Sort_merge_passes','Select_full_join','Select_scan',
  'Table_open_cache_misses','Table_open_cache_overflows',
  'Max_used_connections','Threads_connected','Aborted_clients',
  'Slow_queries','Questions');
SHOW VARIABLES WHERE Variable_name IN (
  'max_connections','table_open_cache','tmp_table_size',
  'max_heap_table_size','temptable_max_ram','join_buffer_size',
  'sort_buffer_size','max_allowed_packet');
```

| What the number tells you | Where to look | If it is bad, change |
|---|---|---|
| `Innodb_buffer_pool_reads` is a large part of `..._read_requests` | the pool cannot hold the hot data | `innodb_buffer_pool_size` |
| `Innodb_buffer_pool_wait_free` grows above 0 | the pool is full and flushing cannot keep up | `innodb_buffer_pool_size`, `innodb_io_capacity` |
| `Innodb_log_waits` grows above 0 | the log buffer is too small for one transaction | `innodb_log_buffer_size` |
| `Innodb_os_log_written` is very large and bursty | the redo log wraps too often | `innodb_redo_log_capacity` |
| `Created_tmp_disk_tables` is a large part of `Created_tmp_tables` | sorts and `GROUP BY` spill to disk | `tmp_table_size`, `max_heap_table_size`, `temptable_max_ram` |
| `Sort_merge_passes` grows above 0 | the sort buffer is too small for that query | `sort_buffer_size` on that session only |
| `Select_full_join` grows above 0 | a join runs without an index | add an index first, then `join_buffer_size` |
| `Table_open_cache_misses` or `..._overflows` grows | the table cache is too small | `table_open_cache` |
| `Max_used_connections` reaches `max_connections` | the server ran out of connection slots | `max_connections` |
| `Innodb_row_lock_waits` and `..._time_avg` are high | two workers want the same row | query and index design, shorter transactions |
| `Aborted_clients` grows, and the error log says `ER_NET_PACKET_TOO_LARGE` | one statement or row is bigger than the packet limit | `max_allowed_packet`, on the server and the client |
| `Slow_queries` grows | the queries are slow, not the server | `performance_schema`, then the query and its index |

`performance_schema` is **ON** by default in 8.4. Use it to find the queries
behind the slow numbers:

```sql
SELECT digest_text, count_star, avg_timer_wait/1e12 AS avg_sec,
       sum_rows_examined, sum_no_index_used
FROM performance_schema.events_statements_summary_by_digest
ORDER BY avg_timer_wait DESC LIMIT 10;
```

### How to decide, in three questions

Before you add any line to `my.cnf`, answer these:

1. **Is the default already the value I would set?** Run
   `mysqld --no-defaults --verbose --help | grep '^innodb-'` on your build. If the
   default is the value you had in mind, the line changes nothing and cannot speed
   anything up.
2. **Did my own run show a win bigger than the run-to-run difference?** On this
   host the same config moved 20-40% between runs. A 10% difference is not a
   result.
3. **What does the change cost?** Memory, safety (lost commits, torn pages), or a
   longer crash recovery. A speed win that risks data is not a tuning choice.

### All performance settings, grouped

Defaults are from the MySQL 8.4 manual. "Leave it" means the default is already
the value you want, so a line in `my.cnf` changes nothing.

**Memory that the server shares (one copy):**

| Setting | Default in 8.4 | When to change |
|---|---|---|
| `innodb_buffer_pool_size` | 128 MB | always size it to your hot data; this is the one clear change |
| `innodb_buffer_pool_instances` | auto (1 when the pool is 1 GiB or less) | set 4-8 when the pool is 8 GB or more |
| `innodb_buffer_pool_chunk_size` | 128 MB | leave it |
| `innodb_log_buffer_size` | 64 MB | only if `Innodb_log_waits` grows |
| `innodb_redo_log_capacity` | 100 MB | only if writes arrive in large bursts |
| `temptable_max_ram` | 3% of RAM, kept in the 1-4 GB range | only if big reports spill to disk |
| `temptable_max_mmap` | 1 GB | leave it |

**Memory for each session (multiply by the number of connections):**

| Setting | Default in 8.4 | When to change |
|---|---|---|
| `join_buffer_size` | 256 KB | set it on the one session that runs a big join, not globally |
| `sort_buffer_size` | 256 KB | set it on the one session that runs a big sort, not globally |
| `read_buffer_size` | 128 KB | only when a sequential scan shows up in the profile |
| `read_rnd_buffer_size` | 256 KB | leave it for InnoDB work |
| `tmp_table_size` | 16 MB | raise it on the session that runs a big `GROUP BY` |
| `max_heap_table_size` | 16 MB | keep it equal to `tmp_table_size` |
| `max_allowed_packet` | 64 MB | raise it when the error log says the packet is too large |
| `net_buffer_length` | 16 KB | leave it |
| `binlog_cache_size` | 32 KB | raise it for big transactions on a server with a binary log |

**Disk and flushing:**

| Setting | Default in 8.4 | When to change |
|---|---|---|
| `innodb_flush_method` | `O_DIRECT` if supported, else `fsync` | already right; no line to add |
| `innodb_io_capacity` | 10000 | lower it on a slow disk; 10000 suits SSD |
| `innodb_io_capacity_max` | 2 x `innodb_io_capacity` | leave it |
| `innodb_flush_neighbors` | 0 | leave it (0 suits SSD) |
| `innodb_max_dirty_pages_pct` | 90 | leave it |
| `innodb_max_dirty_pages_pct_lwm` | 10 | leave it |
| `innodb_lru_scan_depth` | 1024 | leave it |
| `innodb_change_buffering` | `none` (changed in 8.4) | leave it |
| `innodb_change_buffer_max_size` | 25 | raise it for heavy insert/update on secondary indexes |
| `innodb_read_io_threads` | logical CPUs / 2, minimum 4 | leave it |
| `innodb_write_io_threads` | 4 | raise it for heavy writes on a fast disk |
| `innodb_parallel_read_threads` | logical CPUs / 8, minimum 4 | raise it for big scans |
| `innodb_log_writer_threads` | ON | leave it on a busy server |

**Safety, not speed (change only for a benchmark, never for live data):**

| Setting | Default in 8.4 | When to change |
|---|---|---|
| `innodb_flush_log_at_trx_commit` | 1 | keep 1 unless you accept losing one second of commits |
| `innodb_doublewrite` | ON (also `DETECT_ONLY` is possible) | keep it on |
| `sync_binlog` | 1 | keep 1 |
| `log_bin` | ON | keep it on unless you do not need recovery or a replica |
| `innodb_lock_wait_timeout` | 50 s | a behavior setting, not a speed setting |

**Connections and open tables:**

| Setting | Default in 8.4 | When to change |
|---|---|---|
| `max_connections` | 151 | raise it when `Max_used_connections` reaches it |
| `back_log` | auto | leave it |
| `thread_cache_size` | auto | leave it |
| `table_open_cache` | 4000 (autosized at startup) | raise it when `Table_open_cache_misses` grows |
| `table_definition_cache` | auto, capped at 2000 | raise it on a server with many tables |
| `open_files_limit` | auto | raise it at the OS level when the table cache grows |
| `wait_timeout` | 28800 s | lower it to free idle sessions |

**Query plans and temporary tables:**

| Setting | Default in 8.4 | When to change |
|---|---|---|
| `eq_range_index_dive_limit` | 200 | leave it; 0 forces an index dive for every value |
| `range_optimizer_max_mem_size` | 8 MB | raise it for a query with many range conditions |
| `internal_tmp_mem_storage_engine` | `TempTable` | leave it |
| `group_concat_max_len` | 1024 bytes | raise it for a long `GROUP_CONCAT` |
| `innodb_stats_persistent` | ON | leave it |
| `optimizer_switch` | default set | change one flag at a time, with a test |

**Turn these on before the test, not after:**

| Setting | Default in 8.4 | What to do |
|---|---|---|
| `slow_query_log` | OFF | turn it on before the test |
| `long_query_time` | 10 s | lower it to 1 s for the test |
| `log_queries_not_using_indexes` | OFF | turn it on for a short test only |
| `performance_schema` | ON | keep it on; it is the cheapest way to see slow statements |

### Do not copy these lines from an old guide

Each line is either already the default, or worse than it:

| Line from an old guide | What 8.4 does by itself | Result |
|---|---|---|
| `innodb_log_buffer_size=16M` | 64 MB | you make the buffer 4 times smaller |
| `innodb_io_capacity=200` | 10000 | you make it 50 times smaller |
| `innodb_io_capacity=2000` | 10000 | you make it 5 times smaller |
| `innodb_adaptive_hash_index=ON` | OFF | extra memory and latch work, no measured gain |
| `innodb_flush_method=fsync` | O_DIRECT when supported | more double caching |
| `innodb_flush_log_at_trx_commit=1` | already 1 | no change, so no gain |
| `innodb_flush_neighbors=1` | 0, which suits SSD | extra writes |
| `disable_log_bin` | the log is on | it breaks replication and point-in-time recovery, and it was not faster |

### Sweep results: MySQL and Percona together

Nine configs, three runs each, one restart per config, 8 workers, 40 s per run.
The number in the MySQL and Percona columns is **`ticket` throughput, in
operations per second (ops/s)**, averaged over the three runs. A higher number is
better, but only when the gap is bigger than the run-to-run spread (20-40% on this
host).

**How to read the Result column**

- **Reference** — the base file with no change. Every other row is compared to it.
- **No gain** — the difference is smaller than the run-to-run spread. On this host
  that spread was 20-40%, so a 10% move does not show up in this test.
- **Gain; needs a second test** — the row moved more than the spread. It is a lead,
  not a setting to ship.

"Run-to-run spread" in this project means one thing: the difference you get when
you run the same config twice.

| Config | Change against the base file | MySQL `ticket` ops/s | Percona `ticket` ops/s | Result |
|---|---|---:|---:|---|
| `00-baseline` | none | **22.3** | **18.0** | Reference |
| `10-pool-4g` | pool 2 GB → 4 GB | 16.9 | 18.6 | No gain |
| `20-redo-4g` | redo 100 MB → 4 GB | 15.5 | 14.4 | No gain |
| `30-flush-2` | commit flush 1 → 2 | 15.7 | 16.9 | No gain |
| `40-dblwr-off` | doublewrite ON → OFF | 13.4 | 17.0 | No gain |
| `50-binlog-off` | binary log off | 17.9 | 18.0 | No gain |
| `60-flush-fsync` | O_DIRECT → fsync | 16.2 | 13.5 | No gain |
| `70-tmp-1g` | temp tables 16 MB → 1 GB | 16.5 | 8.1 | No gain |
| `80-ahash-on` | adaptive hash index OFF → ON | 16.0 | 17.3 | No gain |

**No config beats the noise.** The same file gave 14.8, 22.1 and 17.1 ops/s on
Percona: a 40% swing with no change at all. Two checks show the gap is the host,
not the setting: a baseline re-measured after the sweep gave 23.2 ops/s, and the
adaptive-hash overlay alone, run on its own, gave 24.3 ops/s where the sweep
averaged 16.0.

So this table is useful for one thing: it shows which values are already the
default. It cannot rank settings on 4 vCPU with one virtual disk.

---

## MariaDB 11.4

Same 8.4 generation of InnoDB, different names and different defaults. Read this
section with the MariaDB manual, not the MySQL one.

### Change this one

| Setting | Value | How you decide |
|---|---|---|
| `innodb_buffer_pool_size` | 50-70% of RAM on a dedicated host | the default is 128 MB, the same as MySQL, and it is the only default that is clearly too small. Size it from your hot data: run `SHOW GLOBAL STATUS LIKE 'Innodb_buffer_pool_reads';` next to `...read_requests` after a day of work. Many disk reads mean the pool is too small |

Everything else the build already does the way we would set it:

- `innodb_flush_method` is **O_DIRECT** by default on Linux.
- `innodb_adaptive_hash_index` is **OFF** by default since 10.5.
- `innodb_doublewrite` is **ON**.
- `innodb_flush_log_at_trx_commit` is **1**.
- `log_bin` is **OFF** until you ask for it, so there is no line to add.

### Check these before you touch them

| Setting | Default in 11.4 | How you decide |
|---|---|---|
| `innodb_io_capacity` | **200** | a disk question, and the default is different from MySQL. On SSD, 200 leaves performance unused; raise it. Do not copy MySQL's 10000 without testing |
| `tmp_memory_table_size` | 16 MB | raise it on the session that runs a big `GROUP BY`, or keep the global value small. It is the MariaDB name for MySQL's `temptable_max_ram` |
| `tmp_disk_table_size` | unlimited | set a limit if a bad report can fill the disk |
| `log_bin` | OFF | turn it on if you need a replica or point-in-time recovery. It costs write throughput and disk space |
| `max_connections` | 151 | the same check as MySQL: compare `Max_used_connections` with `max_connections` |

### Same idea, different name

| Idea | MySQL 8.4 and Percona | MariaDB 11.4 |
|---|---|---|
| Buffer pool size | `innodb_buffer_pool_size` | the same name |
| Buffer pool instances | `innodb_buffer_pool_instances` | **not available** (the build has no such option) |
| Redo log size | `innodb_redo_log_capacity` | `innodb_log_file_size` (default 96 MB) |
| In-memory temp table limit | `temptable_max_ram` (3% of RAM) | `tmp_memory_table_size` (16 MB) |
| Temp table size | `tmp_table_size`, `max_heap_table_size` | the same names |
| Binary log | on by default | **off** by default |
| Default `innodb_io_capacity` | 10000 | **200** |

That last row matters: a file copied from MySQL with `innodb_io_capacity=10000`
is a change on MariaDB, and `200` is the default there.

### Sweep results: MariaDB

Eight configs (there is no `50-binlog-off`, because the log is already off),
three runs each, same 8 workers and 40 s per run. The numbers are **operations
per second (ops/s)** for `ticket`, `log` and `dwh`. A higher number is better,
but only when the gap is bigger than the run-to-run spread (about 54% on this
host).

| Config | Change against the base file | `ticket` ops/s | `log` ops/s | `dwh` ops/s | Result |
|---|---|---:|---:|---:|---|
| `00-baseline` | none | **6.8** | 0.6 | 0.2 | Reference |
| `10-pool-4g` | pool 2 GB → 4 GB | 7.4 | 0.6 | 0.2 | No gain |
| `20-redo-4g` | `innodb_log_file_size` 96 MB → 4 GB | 6.6 | 0.6 | 0.2 | No gain |
| `30-flush-2` | commit flush 1 → 2 | 7.7 | 0.8 | 0.2 | No gain; can lose 1 s of commits |
| `40-dblwr-off` | doublewrite ON → OFF | 9.0 | 0.7 | 0.1 | No gain; unsafe |
| `60-flush-fsync` | O_DIRECT → fsync | 6.3 | 0.7 | 0.2 | No gain |
| `70-tmp-1g` | temp tables 16 MB → 1 GB | 7.2 | **0.9** | 0.2 | Gain on `log`; needs a second test |
| `80-ahash-on` | adaptive hash index OFF → ON | 9.2 | 0.6 | 0.2 | No gain; keep it off |

The `70-tmp-1g` row is the only one that moves more than the run-to-run difference. Even there, the
log baseline itself spreads 36% between runs, and every log config ends with 8
client timeouts. Test it on your own data before you keep it.

Run the sweep yourself with the steps in [DBA-GUIDE.md](DBA-GUIDE.md), section 7.

---

## What this test can and cannot prove

- It **can** show you the default of every variable on the exact build you run,
  with `mysqld --no-defaults --verbose --help`. That alone removes half of the
  advice on the internet.
- It **cannot** rank two settings on this host. The same config moves 40% between
  runs, so a 10-20% difference between two rows means nothing.
- A tuning number needs a faster disk, a longer run, or a bigger dataset than one
  4 vCPU VM gives. Copy the method, then measure on your hardware.

Sources: [MySQL 8.4 InnoDB variables](https://dev.mysql.com/doc/refman/8.4/en/innodb-parameters.html),
[MySQL 8.4 server variables](https://dev.mysql.com/doc/refman/8.4/en/server-system-variables.html),
[MariaDB InnoDB variables](https://mariadb.com/docs/server/server-usage/storage-engines/innodb/innodb-system-variables),
[MariaDB replication and binary log](https://mariadb.com/docs/server/ha-and-performance/standard-replication/replication-and-binary-log-system-variables).
