# Server parameters: what to change, and what to leave alone

Two engine families are tested here, and they need two sections:

- **MySQL 8.4 and Percona 8.4** use the same variables with the same defaults,
  so one server file and one set of advice covers both.
- **MariaDB 11.4** uses the same ideas with different names and different
  defaults, so it has its own section.

The rule on this page: a setting is worth changing only when its value is **not**
the default. A value that is already the default cannot give a gain, so it stays
where the build put it.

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

### Change these two

| Setting | Value | Why |
|---|---|---|
| `innodb_buffer_pool_size` | 50-70% of RAM on a dedicated host (4 GB on our 7.5 GB VM) | the default is **128 MB**, which cannot hold any part of a 15 GB working set. This is the one default that is clearly too small. Decide the size from your hot data: run `SHOW GLOBAL STATUS LIKE 'Innodb_buffer_pool_reads';` against `...read_requests` after a day. Many disk reads mean the pool is too small |
| `innodb_flush_method` | `O_DIRECT` | it stops MySQL and the OS from caching the same pages twice. Some hosts already choose it; check before you set it (below) |

```bash
mysqld --no-defaults --verbose --help | grep '^innodb-flush-method'
```

Two settings give real speed and cost real safety. They are **not** recommended,
and the stress test did not show a gain from either:

- `innodb_flush_log_at_trx_commit=2`: can lose up to one second of committed
  transactions on a crash. Our three runs did not repeat the win it showed once.
- `innodb_doublewrite=OFF`: a torn page becomes unrecoverable. It was 40%
  slower on ticketing in our runs.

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

### Check these before you touch them

These settings are **not** "leave it forever". Each one depends on your host or
your data. The third column says what to look at, and where to look.

| Setting | Default in 8.4 | How you decide |
|---|---|---|
| `max_connections` | 151 | run `SHOW GLOBAL STATUS LIKE 'Max_used_connections';` and `SHOW VARIABLES LIKE 'max_connections';`. If the first number reaches the second, raise the second. Each connection costs memory. Our 32 workers never came near 151. Our test file sets 300, but no run needed it |
| `innodb_flush_log_at_trx_commit` | 1 | a business question, not a speed question. Any value above 1 can lose up to one second of committed transactions on a crash. If losing that is acceptable, test 2; otherwise keep 1 |
| `innodb_doublewrite` | ON | a recovery question. With it off, a torn page is unrecoverable. No measured gain here, so keep it on |
| `innodb_io_capacity` | 10000 | a disk question. 10000 suits SSD. On a spinning disk or a slow virtual disk, a lower value is correct. `200` from old guides is 50 times smaller |
| `innodb_log_buffer_size` | 64 MB | raise it only if one transaction writes many MB (bulk load, large blob). Old guides say 16 MB, which makes it smaller |
| `innodb_redo_log_capacity` | 100 MB | raise it if your writes arrive in large bursts. 4 GB gave no change bigger than the run-to-run difference on our host |
| `tmp_table_size`, `max_heap_table_size` | 16 MB | raise them **on the session** that runs a big `GROUP BY` or sort. A global raise costs memory for every session, and gave no gain here |
| `temptable_max_ram` | 1 GB | a memory question: how large do your in-memory temp tables get, and how much RAM can you give them |
| `innodb_buffer_pool_instances` | 0 (auto) | it only matters when the pool is large. At 2 GB, two instances made no difference. Set 4-8 when the pool is 8 GB or more |
| `innodb_adaptive_hash_index` | OFF | test it **only** if your workload is mostly reads. MariaDB and MySQL both ship it off for write-heavy work |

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

Nine configs, three runs each, one restart per config, 8 workers, 40 s. Numbers
are `ticket` ops/s, averaged over the three runs.

**How to read the verdict column**

- **starting point** — the base file with no change. Every other row is compared
  to it.
- **cannot tell** — the change is smaller than the difference between two runs of
  the same file. On this host that difference was 20-40%. A setting that moves the
  rate by 10% does not show up in this test.
- **above the run-to-run difference** — the row moved more than that. It is still
  only a lead, because one host cannot prove a setting.

"Noise" in this project means one thing: the difference you get when you run the
same config twice.

| Config | Change against the base file | MySQL | Percona | Verdict |
|---|---|---:|---:|---|
| `00-baseline` | none | **22.3** | **18.0** | starting point |
| `10-pool-4g` | pool 2 GB → 4 GB | 16.9 | 18.6 | cannot tell |
| `20-redo-4g` | redo 100 MB → 4 GB | 15.5 | 14.4 | cannot tell |
| `30-flush-2` | commit flush 1 → 2 | 15.7 | 16.9 | cannot tell |
| `40-dblwr-off` | doublewrite ON → OFF | 13.4 | 17.0 | cannot tell |
| `50-binlog-off` | binary log off | 17.9 | 18.0 | cannot tell |
| `60-flush-fsync` | O_DIRECT → fsync | 16.2 | 13.5 | cannot tell |
| `70-tmp-1g` | temp tables 16 MB → 1 GB | 16.5 | 8.1 | cannot tell |
| `80-ahash-on` | adaptive hash index OFF → ON | 16.0 | 17.3 | cannot tell |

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
| In-memory temp table limit | `temptable_max_ram` (1 GB) | `tmp_memory_table_size` (16 MB) |
| Temp table size | `tmp_table_size`, `max_heap_table_size` | the same names |
| Binary log | on by default | **off** by default |
| Default `innodb_io_capacity` | 10000 | **200** |

That last row matters: a file copied from MySQL with `innodb_io_capacity=10000`
is a change on MariaDB, and `200` is the default there.

### Sweep results: MariaDB

Eight configs (there is no `50-binlog-off`, because the log is already off),
three runs each, same 8 workers and 40 s.

| Config | Change against the base file | ticket | log | dwh | Verdict |
|---|---|---:|---:|---:|---|
| `00-baseline` | none | **6.8** | 0.6 | 0.2 | starting point |
| `10-pool-4g` | pool 2 GB → 4 GB | 7.4 | 0.6 | 0.2 | cannot tell |
| `20-redo-4g` | `innodb_log_file_size` 96 MB → 4 GB | 6.6 | 0.6 | 0.2 | cannot tell |
| `30-flush-2` | commit flush 1 → 2 | 7.7 | 0.8 | 0.2 | cannot tell, and it can lose a second of commits |
| `40-dblwr-off` | doublewrite ON → OFF | 9.0 | 0.7 | 0.1 | cannot tell, and it is unsafe |
| `60-flush-fsync` | O_DIRECT → fsync | 6.3 | 0.7 | 0.2 | cannot tell |
| `70-tmp-1g` | temp tables 16 MB → 1 GB | 7.2 | **0.9** | 0.2 | **+63% on `log`, bigger than the ±54% run-to-run difference**: a lead to test, not a setting to ship |
| `80-ahash-on` | adaptive hash index OFF → ON | 9.2 | 0.6 | 0.2 | cannot tell; the manual says keep it off |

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
