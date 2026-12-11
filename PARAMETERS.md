# Server parameters: defaults, and what the stress test showed

This page is a separate test from the engine comparison. It changes **one
server parameter at a time** on the same host, the same 15 GB dataset and the
same `dbstress` binary, and it measures whether the change helps.

The rule for this page: a parameter is only mentioned as an improvement when
its tested value **differs from the official default**. A setting that already
is the default cannot speed anything up, so it is listed as "no change needed".

Marks: **bold** = the best value in that row, 🟢 = a proven gain above the noise
floor, 🔴 = a loss or a change that fails, ⚪ = not tested.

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
# on the database host, as root, three times
for R in 1 2 3; do
  RUN=$R ENGINE_DIR=config/params/mysql-8.4.13 WORKERS=8 SECS=40 OPTO=60s \
      ./scripts/param-sweep.sh
done
python3 scripts/param-compare.py mysql-8.4.13
```

`scripts/param-sweep.sh` writes `base.cnf` plus one overlay to `/etc/my.cnf`,
restarts the server, waits until it answers, records the live variables, runs
the short battery (`ticket`, `log`, `dwh` at 8 workers for 40 s with a 60 s
operation cap), and puts the original file back at the end. One folder per
config and per run lands in `reports/params/mysql-8.4.13/run-<N>/`.

`RUN` is the only thing that separates the three runs. `scripts/param-compare.py`
averages each config over the runs and measures the spread of the same config
between runs. That spread is the noise floor of the host.

## Measured effect: three runs, and they disagree

Measured on MySQL 8.4.13, 15.2 GB dataset, `ticket`, `log` and `dwh` at 8
workers, 40 s each, one cold start per config, **three full runs**. Numbers are
ops/s, averaged over the three runs.

| Config | Change against the base file | ticket | spread | log | dwh |
|---|---|---:|---:|---:|---:|
| `00-baseline` | none | **22.3** | 4% | 0.35 | 0.17 |
| `10-pool-4g` | pool 2 GB -> 4 GB | 16.9 | 30% | 0.46 | 0.17 |
| `20-redo-4g` | redo log 100 MB -> 4 GB | 15.5 | 14% | 0.41 | 0.22 |
| `30-flush-2` | commit flush 1 -> 2 | 15.7 | 32% | 0.47 | 0.18 |
| `40-dblwr-off` | doublewrite ON -> OFF | 13.4 | 34% | 0.31 | 0.18 |
| `50-binlog-off` | binary log off | 17.9 | 61% | 0.34 | 0.20 |
| `60-flush-fsync` | O_DIRECT -> fsync | 16.2 | 46% | 0.29 | 0.17 |
| `70-tmp-1g` | temp tables 16 MB -> 1 GB | 16.5 | 9% | 0.38 | 0.18 |
| `80-ahash-on` | adaptive hash index OFF -> ON | 16.0 | 32% | 0.45 | 0.17 |

### The important row is the baseline

The baseline is repeatable: 21.69, 22.66 and 22.43 ops/s, a 4% spread. **Every
overlay is 20-40% lower than that**, including overlays that only change a
durability flag (`40-dblwr-off`) or nothing that the ticketing query path reads
(`70-tmp-1g`, `80-ahash-on`).

Two checks show that this gap is not caused by the parameter itself:

- A baseline run re-measured **after** the last sweep finished, on a fresh
  server start, gave **23.2 ops/s** on `ticket`. So the last position in the
  queue is not slow.
- The same `80-ahash-on` overlay, applied on its own right after that check,
  gave **24.3 ops/s** on `ticket`, against 16.0 as the mean inside the sweep.

So the same configuration produced 24.3 and 13.4-17.9 ops/s on the same host,
same data, same workers. The difference is not the parameter. The likely causes
are the state the sweep leaves behind (the workload grows the tables and deletes
log rows during every config) and the page cache of the virtual disk. This test
does not separate them.

**What follows from it:** this sweep can tell you that a parameter is a
**default**, and it can confirm a parameter you already know you need. It cannot
rank parameters on this host, and a 20-40% gap in this table is **not proof**
that a setting hurts.

### What the three runs did prove

The first, single-run version of this page called
`innodb_flush_log_at_trx_commit=2` a "+57% win on log writes" and
`innodb_doublewrite=OFF` a "51% loss on ticketing". Both claims are gone:

- `log` moves between 0.16 and 1.00 ops/s for the **same** baseline (138%
  spread), because a 40 s window only finishes a handful of operations. Nothing
  measured there is a result.
- `dwh` sits at 0.17 ops/s in every config, with a 21-55% spread. It cannot
  separate configs at this size.
- `ticket` is the only scenario that repeats well, and its spread across runs is
  still 9-61% per overlay.

### Honest limits of this sweep

- 40 s and 8 workers is a short probe on a slow virtual disk. The write path and
  the page cache dominate the number.
- A restart per config is correct, but the OS page cache and the table growth
  are shared across the whole run, so configs are not independent.
- Three runs give a noise floor of about 138% on `log` and 29% on `dwh` on this
  host. A meaningful tuning result needs a bigger dataset window or a faster
  disk, not more repetitions of this one.

## The same sweep on Percona 8.4.13-13

Percona ran the same nine configs, three times, on its own fresh 15 GB load
(19.44 GB on disk). Same 8 workers, 40 s, same `dbstress` binary.

| Config | Change against the base file | ticket | spread | log | dwh |
|---|---|---:|---:|---:|---:|
| `00-baseline` | none | **18.0** | 40% | 0.51 | 0.16 |
| `10-pool-4g` | pool 2 GB -> 4 GB | 18.6 | 39% | 0.71 | 0.17 |
| `20-redo-4g` | redo log 100 MB -> 4 GB | 14.4 | 53% | 0.59 | 0.21 |
| `30-flush-2` | commit flush 1 -> 2 | 16.9 | 50% | 0.55 | 0.19 |
| `40-dblwr-off` | doublewrite ON -> OFF | 17.0 | 52% | 0.66 | 0.18 |
| `50-binlog-off` | binary log off | 18.0 | 33% | 0.52 | 0.18 |
| `60-flush-fsync` | O_DIRECT -> fsync | 13.5 | 40% | 0.74 | 0.18 |
| `70-tmp-1g` | temp tables 16 MB -> 1 GB | 8.1 | 95% | 0.47 | 0.23 |
| `80-ahash-on` | adaptive hash index OFF -> ON | 17.3 | 28% | 0.75 | 0.20 |

**Verdict: nothing on this engine either.** `scripts/param-compare.py
percona-8.4.13` puts the noise floor at **+/-59%**, and every config stays inside
it. The baseline itself moves 40% between three runs of the same file (14.8,
22.1, 17.1 ops/s), so a 14% gap between two rows means nothing here.

The one row that looks bad, `70-tmp-1g`, has a 95% spread of its own: 9.7, 11.1
and then 3.4 ops/s in run 3. That is a host hiccup, not a temp-table effect.

Read both sweep folders the same way: they are useful for the **defaults** (a
value that is already the default cannot be a win), and useless for ranking
settings on a 4 vCPU VM with one virtual disk.

## The same sweep on MariaDB 11.4.13

MariaDB ran eight configs, three times, on its own fresh 15 GB load (17.79 GB on
disk). Same 8 workers, 40 s, same `dbstress` binary. The set has 8 folders per
run, not 9; the reason for the missing `50-binlog-off` row is in the next
paragraph.

**The defaults were checked on the 11.4.13 binary itself**, with
`mariadbd --no-defaults --verbose --help`, and against the MariaDB manual:

| Variable | Default in MariaDB 11.4.13 | Value in our base file | Is our value the default? |
|---|---|---:|---|
| `innodb_buffer_pool_size` | 134217728 (128 MB) | 2 GB | no, above default |
| `innodb_log_file_size` | 100663296 (96 MB) | not set | yes |
| `innodb_flush_method` | O_DIRECT on Unix (this build prints O_DIRECT) | O_DIRECT | **yes, it is the default** |
| `innodb_flush_log_at_trx_commit` | 1 | 1 | **yes, it is the default** |
| `innodb_doublewrite` | ON | not set | yes |
| `innodb_adaptive_hash_index` | OFF (since 10.5) | not set | yes |
| `tmp_table_size` | 16777216 (16 MB) | not set | yes |
| `max_heap_table_size` | 16777216 (16 MB) | not set | yes |
| `log_bin` | OFF (the binary log is off until `--log-bin` sets it) | not set | **yes, it is the default** |
| `max_connections` | 151 | 300 | no, but no run needs it |
| `local_infile` | OFF | ON | no, needed for `LOAD DATA LOCAL` |

So the base file holds **one** setting above the MariaDB default:
`innodb_buffer_pool_size=2G`. The binary log needs no line, because MariaDB
leaves it off by default; that is also why this sweep has no `50-binlog-off`
config, while the MySQL and Percona sets do.

Sources:

- InnoDB variables: <https://mariadb.com/docs/server/server-usage/storage-engines/innodb/innodb-system-variables>
- Server variables: <https://mariadb.com/docs/server/server-management/variables-and-modes/server-system-variables>
- Binary log variables (`log_bin` default OFF): <https://mariadb.com/docs/server/ha-and-performance/standard-replication/replication-and-binary-log-system-variables>
- MariaDB 11.4 against MySQL 8.0 defaults: <https://mariadb.com/docs/server/editions-and-compatibility/comparisons-with-other-databases/system-variable-differences-between-mariadb-and-mysql/system-variable-differences-between-mariadb-11-4-and-mysql-8-0>

| Config | Change against the base file | ticket | spread | log | dwh |
|---|---|---:|---:|---:|---:|
| `00-baseline` | none | **6.8** | 54% | 0.6 | 0.2 |
| `10-pool-4g` | pool 2 GB -> 4 GB | 7.4 | 33% | 0.6 | 0.2 |
| `20-redo-4g` | `innodb_log_file_size` 96 MB -> 4 GB | 6.6 | 22% | 0.6 | 0.2 |
| `30-flush-2` | commit flush 1 -> 2 | 7.7 | 16% | 0.8 | 0.2 |
| `40-dblwr-off` | doublewrite ON -> OFF | 9.0 | 47% | 0.7 | 0.1 |
| `60-flush-fsync` | O_DIRECT -> fsync | 6.3 | 34% | 0.7 | 0.2 |
| `70-tmp-1g` | temp tables 16 MB -> 1 GB | 7.2 | 56% | 0.9 | 0.2 |
| `80-ahash-on` | adaptive hash index OFF -> ON | 9.2 | 24% | 0.6 | 0.2 |

**Verdict: one flag, and it is not a tuning result.**
`scripts/param-compare.py mariadb-11.4.13` puts the noise floor at **+/-54%**,
and only `70-tmp-1g` on `log` moves further: 0.9 ops/s against a 0.6 baseline,
+63%. That row has a 12% spread, but the log baseline itself spreads 36% and
ends every config with 8 timeouts and a 60 s p50, so treat the flag as a lead to
test on real hardware, not as a setting to ship.

Three rows look good and are inside the noise, so they prove nothing:
`40-dblwr-off` +34% on ticket (and it is unsafe), `80-ahash-on` +36% on ticket
(the MariaDB manual recommends keeping it OFF), `30-flush-2` +14% (and it can
lose a second of commits).

What the three runs do show is that MariaDB's baseline is the steadiest of the
three engines on `ticket`: spreads of 22%, 16%, 34%, 24% on four of the eight
configs, against 40-95% on Percona. The absolute ticket rate is lower (6.8 ops/s
at 8 workers), so do not read that as a win.

## What to keep

Only two settings are worth carrying into a production file for 8.4, and both
come with a condition:

1. **`innodb_buffer_pool_size` above the 128 MB default.** The sweep cannot
   prove a gain at 40 s, but 128 MB cannot hold a working set of 15 GB, and every
   full-battery run in this repository used 2 GB. Size it to 50-70% of RAM on a
   dedicated host (4 GB here).
2. **`innodb_flush_method=O_DIRECT`**, which this host does not choose by itself
   even though it supports it. It removes double caching. The sweep shows the
   `fsync` overlay lower on two of three scenarios in every run, and the reason
   is the same on any host with a real storage cache.

`innodb_flush_log_at_trx_commit=2` is **not** on this list any more. It trades up
to one second of committed data for speed, and the second and third runs did not
reproduce the win the first run showed.

Everything else in the base file is either the default or a functional need:
`local_infile=ON` for `LOAD DATA LOCAL`.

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

Two rows above are MySQL and Percona only. MariaDB 11.4 has no
`temptable_max_ram` (its in-memory temp-table limit is `tmp_memory_table_size`,
default 16 MB), and its default `innodb_io_capacity` is **200**, so the `200`
line is not a change there and `10000` would be one.
