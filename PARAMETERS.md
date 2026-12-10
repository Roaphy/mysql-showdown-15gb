# Server parameters: defaults, and what the stress test showed

This page is a separate test from the engine comparison. It changes **one
server parameter at a time** on the same host, the same 15 GB dataset and the
same `dbstress` binary, and it measures whether the change helps.

The rule for this page: a parameter is only mentioned as an improvement when
its tested value **differs from the official default**. A setting that already
is the default cannot speed anything up, so it is listed as "no change needed".

## How the defaults were checked

Two sources, both for the exact build on the test host (MySQL Community Server
8.4.13):

1. The binary itself, with no configuration file:
   `mysqld --no-defaults --verbose --help` prints the compiled default of every
   variable. That is the value the server uses when nothing overrides it.
2. The official manual pages, linked in the table below.

The numbers below come from that binary, not from an older MySQL version. MySQL
8.4 changed several defaults, so advice written for 8.0 is often wrong now.

## Defaults on this build

| Variable | Default in MySQL 8.4.13 | Value in our base file | Is our value the default? |
|---|---|---:|---|
| `innodb_buffer_pool_size` | 134217728 (128 MB) | 2 GB | no, above default |
| `innodb_buffer_pool_instances` | 0 (auto: 1 when the pool is 1 GB or less) | 2 | no |
| `innodb_redo_log_capacity` | 104857600 (100 MB) | not set | yes |
| `innodb_log_buffer_size` | 67108864 (64 MB) | not set | yes |
| `innodb_flush_log_at_trx_commit` | 1 | 1 | **yes, it is the default** |
| `innodb_flush_method` | O_DIRECT when supported, else fsync (this host reports `fsync`) | O_DIRECT | no |
| `innodb_io_capacity` | 10000 | not set | yes |
| `innodb_io_capacity_max` | 4294967295 (auto) | not set | yes |
| `innodb_doublewrite` | ON | not set | yes |
| `innodb_flush_neighbors` | 0 | not set | yes |
| `innodb_adaptive_hash_index` | OFF | not set | yes |
| `innodb_page_cleaners` | 1 | not set | yes |
| `innodb_read_io_threads` | 4 | not set | yes |
| `innodb_write_io_threads` | 4 | not set | yes |
| `innodb_parallel_read_threads` | 4 | not set | yes |
| `tmp_table_size` | 16777216 (16 MB) | not set | yes |
| `max_heap_table_size` | 16777216 (16 MB) | not set | yes |
| `temptable_max_ram` | 1073741824 (1 GB) | not set | yes |
| `sort_buffer_size` | 262144 (256 KB) | not set | yes |
| `join_buffer_size` | 262144 (256 KB) | not set | yes |
| `table_open_cache` | 4000 | not set | yes |
| `max_connections` | 151 | 300 | no, but no run needs it |
| `local_infile` | OFF | ON | no, needed for `LOAD DATA LOCAL` |
| `sync_binlog` | 1 | not set | yes |
| `innodb_stats_persistent` | ON | not set | yes |
| `innodb_autoinc_lock_mode` | 2 | not set | yes |
| `cte_max_recursion_depth` | 1000 | 1000 on the session that seeds `d_date` | yes |

Documentation for every row:

- InnoDB variables: <https://dev.mysql.com/doc/refman/8.4/en/innodb-parameters.html>
- Server variables: <https://dev.mysql.com/doc/refman/8.4/en/server-system-variables.html>
- Binary log options: <https://dev.mysql.com/doc/refman/8.4/en/replication-options-binary-log.html>

### Settings that older guides tell you to change, and you should not

These are copied from MySQL 8.0 days and are now the default, or worse than the
default. Do not put them in a tuning file for 8.4:

| Advice you still see | Reality in 8.4 | Consequence |
|---|---|---|
| `innodb_log_buffer_size=16M` | default is 64 MB | you make it smaller |
| `innodb_io_capacity=200` | default is 10000 | you make it 50 times smaller |
| `innodb_io_capacity=2000` | default is 10000 | you make it 5 times smaller |
| `innodb_adaptive_hash_index=ON` | default is OFF | extra memory and latch work for no gain |
| `innodb_flush_method=fsync` | O_DIRECT is used when supported | more double caching |
| `innodb_flush_log_at_trx_commit=1` | that is the default | no change, so no gain |
| `innodb_flush_neighbors=1` | default is 0, which suits SSD | extra writes |

The one exception is `innodb_buffer_pool_size`: its default is still 128 MB,
which is far too small for a 15 GB dataset, so raising it is a real change.

## How the sweep runs

```bash
# on the database host, as root
ENGINE_DIR=config/params/mysql-8.4.13 WORKERS=8 SECS=40 OPTO=60s \
    ./scripts/param-sweep.sh
python3 scripts/param-compare.py mysql-8.4.13
```

`scripts/param-sweep.sh` writes `base.cnf` plus one overlay to `/etc/my.cnf`,
restarts the server, waits until it answers, records the live variables, runs
the short battery (`ticket`, `log`, `dwh` at 8 workers for 40 s with a 60 s
operation cap), and puts the original file back at the end. One folder per
config lands in `reports/params/mysql-8.4.13/<config>/`.

`scripts/param-compare.py` prints the change against `00-baseline` and marks
anything inside a +/-5% band as noise.

## Measured effect

Measured on MySQL 8.4.13, 15.2 GB dataset, `ticket`, `log` and `dwh` at 8
workers, 40 s each, one cold start per config. Numbers are ops/s.

| Config | Change against the base file | ticket | log | dwh | Reading |
|---|---|---:|---:|---:|---|
| `00-baseline` | none | 21.7 | 0.6 | 0.2 | reference |
| `base` | **none, a second run of the same file** | 14.5 | 0.5 | - | **repeatability check** |
| `10-pool-4g` | pool 2 GB -> 4 GB | 16.0 | 0.8 | 0.2 | inside the repeat spread |
| `20-redo-4g` | redo log 100 MB -> 4 GB | 14.0 | 0.6 | 0.2 | inside the repeat spread |
| `30-flush-2` | commit flush 1 -> 2 | 12.7 | **1.0** | 0.2 | **+57% on log writes** |
| `40-dblwr-off` | doublewrite ON -> OFF | 10.7 | 0.6 | 0.2 | ticketing clearly worse |
| `50-binlog-off` | binary log off | 22.4 | 0.4 | 0.3 | no gain on writes |
| `60-flush-fsync` | O_DIRECT -> fsync | 13.8 | 0.4 | 0.1 | worse on two of three |
| `70-tmp-1g` | temp tables 16 MB -> 1 GB | 16.5 | 0.6 | 0.2 | no change |
| `80-ahash-on` | adaptive hash index OFF -> ON | 18.5 | 0.8 | 0.2 | inside the repeat spread |

Full detail: `reports/params/mysql-8.4.13/`, or run
`python3 scripts/param-compare.py mysql-8.4.13` again.

### Read this before you trust any row

The folder `base` is the same configuration as `00-baseline`, measured again by
accident. It is the most useful row in the table:

- ticketing: 21.7 then 14.5 ops/s, a **33% drop with no change at all**;
- log: 0.6 then 0.5 ops/s, a 25% drop with no change at all.

So a difference below about 30% in this sweep is **not a result**. It is the
spread of this host (4 vCPU, shared virtual disk, 15 GB of data, 40 s per
scenario). Only one change went clearly above that spread:

- `innodb_flush_log_at_trx_commit=2` gave **+57%** on the write-heavy log
  scenario, and it costs durability: a host crash can lose up to one second of
  committed transactions. It is a choice about data loss, not a free speed-up.

Three changes moved the other way, and two of them are worth knowing:

- `innodb_doublewrite=OFF` made ticketing **51% worse**, so the saved page write
  did not pay for itself here.
- `innodb_flush_method=fsync` made ticketing 36% and log 33% worse than
  `O_DIRECT`, which is the expected direction on a virtual disk.
- turning the binary log off gave no write gain (22.4 against 21.7 on ticketing),
  because the write path was not log-bound at 8 workers.

### Honest limits of this sweep

- One run per config. With a 30% repeat spread you need **three runs and the
  median** before you accept a change. The script can do this: run it three
  times into three engine folders, or repeat the whole sweep and compare.
- 40 s and 8 workers is a short probe. It shows direction, not a stable number.
- The 60 s operation cap stops the longest reports, so `dwh` reads 0.2 ops/s in
  almost every row. It cannot separate configs at that size; use a longer run
  with 2-4 workers for the warehouse.
- A restart per config is correct, but the operating system page cache still
  holds data from the run before. The first config therefore starts warmer than
  the last.

## What to keep

Only two settings are worth carrying into a production file for 8.4, and both
come with a condition:

1. **`innodb_buffer_pool_size` above the 128 MB default.** The sweep cannot
   prove a gain at 40 s, but 128 MB cannot hold a working set of 15 GB, and every
   full-battery run in this repository used 2 GB. Size it to 50-70% of RAM on a
   dedicated host (4 GB here).
2. **`innodb_flush_log_at_trx_commit=2`, only for load or analytics hosts** that
   can lose the last second of commits. It is the one measured win (+57% on log
   writes). Never on a payments primary.

Everything else in the base file is either the default or a functional need:
`local_infile=ON` for `LOAD DATA LOCAL`, and `O_DIRECT`, which this host does not
pick by itself even though it supports it.

## What not to keep

These were tested and gave nothing above the repeat spread, or made a scenario
worse. Do not ship them on the strength of an old guide:

- `innodb_redo_log_capacity=4G`
- `innodb_doublewrite=OFF` (also unsafe)
- `disable_log_bin` (also breaks replication and point-in-time recovery)
- `innodb_flush_method=fsync`
- `tmp_table_size` / `max_heap_table_size` / `temptable_max_ram` raised
- `innodb_adaptive_hash_index=ON`
- `innodb_log_buffer_size=16M` (below the 64 MB default)
- `innodb_io_capacity=200` or `2000` (the default is 10000)
- `innodb_flush_log_at_trx_commit=1` (it is already the default)
- `max_connections=300` for this workload: 8-32 workers never needed more than
  the default 151.
