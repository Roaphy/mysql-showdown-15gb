# DBA guide

This page is for the person who runs the tests and reads the numbers. It covers
the whole path: install an engine, build the 15 GB dataset, run the battery, run
a parameter sweep, and read the result without fooling yourself.

Read [RESULTS.md](RESULTS.md) for the numbers and [PARAMETERS.md](PARAMETERS.md)
for the server settings. This page is the runbook.

Marks used in the tables of this project: **bold** = the best value in that row.

---

## 1. What the suite gives you

Four mock systems in one database:

| System | What it proves |
|---|---|
| Ticketing | write transactions, row locks, FULLTEXT search, 30-day SLA report |
| Payments | JSON writes and reads, idempotency on a unique key, multi-row money transactions |
| Logs | bulk append, partitioned time ranges, level counts, retention delete |
| Data warehouse | star joins, ROLLUP, window functions, upsert of a daily summary |

The five workload types these cover are listed in [README.md](README.md)
("The five workload types tested"). `mixed`, `analytics` and `deadlock` combine the
four systems above.

Every scenario also reports p50, p95, p99 and max latency per operation, plus a
count of errors. That is what a DBA needs: not one big number, but which
operation saturates and what the slow tail looks like.

**What it does not prove.** It is one workload on one host. It does not measure
replication lag, failover, backup time, or mixed OLTP plus OLAP on separate
machines. Do not use it to size a cluster.

---

## 2. Host and time budget

What the committed run used, and what you should expect on similar hardware:

| Item | Value |
|---|---|
| OS | Rocky Linux 9.9 |
| CPU / RAM | 4 vCPU / 7.5 GB |
| Disk | 55 GB, single virtual disk. **Not fast**: plan the time below |
| Free space needed | about 30 GB (10 GB of TSV plus 17 GB of tables) |
| TSV generation (`dbseed`) | 3 min 31 s |
| Parallel load (`load-data.sh`) | 45 s to 9.5 min per table |
| Index build after load | about 23 min (1397 s) |
| Full battery, 7 scenarios | about 20 min at 16 workers |
| Parameter sweep, 9 configs | about 40 min |

If your disk is faster, these numbers get much smaller. If you have less than
30 GB free, reduce `-logs` and `-facts` in `dbseed`, but then do **not** compare
your numbers with the ones in `RESULTS.md`.

---

## 3. Install one engine on the host

The host antivirus blocked `.rpm` downloads, so every engine is installed from
the **official `.tar.xz` tarball**. The steps are the same for MySQL, Percona
and MariaDB, which keeps the comparison fair.

```bash
# 1. user and directories (once)
useradd -r -s /bin/false mysql
mkdir -p /usr/local/mysql /var/lib/mysql /var/run/mysqld /var/log/mysql
chown -R mysql:mysql /var/lib/mysql /var/run/mysqld /var/log/mysql

# 2. unpack the tarball for this engine
tar -xf mysql-8.4.13-linux-glibc2.28-x86_64.tar.xz -C /usr/local
mv /usr/local/mysql-8.4.13-linux-glibc2.28-x86_64 /usr/local/mysql   # first time only

# 3. empty data directory, then initialise
rm -rf /var/lib/mysql/*
/usr/local/mysql/bin/mysqld --defaults-file=/etc/my.cnf --initialize-insecure --user=mysql

# 4. service
cat > /etc/systemd/system/mysqld.service <<'UNIT'
[Unit]
Description=MySQL 8.4 Community Server
After=network.target

[Service]
User=mysql
Group=mysql
Type=notify
ExecStart=/usr/local/mysql/bin/mysqld --defaults-file=/etc/my.cnf
LimitNOFILE=65535
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload && systemctl start mysqld
```

`--initialize-insecure` creates `root` with no password. That is fine only on a
host with no network exposure and no other accounts.

**MariaDB needs one extra library.** Its 11.4.13 tarball links `libcrypt.so.1`,
which Rocky 9 no longer ships. Without it `mariadbd` exits at once with
`error while loading shared libraries: libcrypt.so.1`:

```bash
dnf -y --disablerepo='*' --enablerepo='baseos,appstream,extras' install libxcrypt-compat
```

Disable the other repositories by name here, not with a pattern: the Percona
repositories that the RPM install adds are blocked by the antivirus on this
network, and `dnf` then fails before it installs anything.

**Percona Server 8.4.13-13 is the exception.** Its glibc 2.28 tarball needs
`libssl.so.1.1`, which Rocky 9 does not ship, so the binary does not start:

```
/usr/local/percona/bin/mysqld: error while loading shared libraries:
libssl.so.1.1: cannot open shared object file
```

Install it from the official el9 RPMs instead, then point `basedir` at `/usr`:

```bash
BASE=https://repo.percona.com/ps-84-lts/yum/release/9/RPMS/x86_64
V=8.4.13-13.1.el9
for p in server client shared; do
    curl -fLO "$BASE/percona-server-$p-$V.x86_64.rpm"
done
curl -fLO "$BASE/percona-icu-data-files-$V.x86_64.rpm"

dnf -y --disablerepo='percona*' --disablerepo='pdps*' install libatomic net-tools
# --nodeps only because percona-telemetry-agent is not published for this build
rpm -ivh --nodeps percona-server-*.rpm percona-icu-data-files-*.rpm
```

The server binary is then `/usr/sbin/mysqld`, and the unit file points there.
Stop and reset the previous unit before you wipe the data directory, or its
`Restart=on-failure` puts files back while you initialize:

```bash
systemctl stop mysqld; systemctl disable mysqld; systemctl reset-failed mysqld
rm -rf /var/lib/mysql; mkdir -p /var/lib/mysql; chown mysql:mysql /var/lib/mysql
```
If you skip that, `--initialize` stops with `the data directory has files in it`,
and every later start fails with `File ./ibdata1: 'open' returned OS error 71`.

**Never start `mysqld` while `--initialize` is still running.** The two processes
then write the same `ibdata1` and you get
`Header page consists of zero bytes`. Stop everything, wipe the directory, and
initialize again.

### Client file and the test user

```bash
cat > /root/.my.cnf <<'CNF'
[client]
socket=/var/lib/mysql/mysql.sock
user=root
CNF

mysql -e "
  CREATE DATABASE IF NOT EXISTS stressdb;
  CREATE USER IF NOT EXISTS 'stress'@'localhost' IDENTIFIED BY 'Stress2026';
  GRANT ALL ON stressdb.* TO 'stress'@'localhost';
  FLUSH PRIVILEGES;"
```

`Stress2026` is a throw-away password for a lab host. Change it if the host is
not isolated, and change `DSN` to match.

---

## 4. Server file for the comparison

Identical for all engines (`/etc/my.cnf`):

```ini
[mysqld]
basedir=/usr/local/mysql
datadir=/var/lib/mysql
socket=/var/lib/mysql/mysql.sock
pid-file=/var/run/mysqld/mysqld.pid
log-error=/var/log/mysql/error.log
local_infile=ON
max_connections=300
skip_name_resolve=ON
character-set-server=utf8mb4
innodb_buffer_pool_size=2G
innodb_buffer_pool_instances=2
innodb_flush_method=O_DIRECT

[client]
socket=/var/lib/mysql/mysql.sock
```

Notes for the DBA:

- `local_infile=ON` is needed by `LOAD DATA LOCAL INFILE`. It is a functional
  need, not a tuning change.
- `innodb_flush_log_at_trx_commit` is **not** in the file. Its default is 1,
  which is what the committed runs used.
- `innodb_buffer_pool_instances` exists on MySQL and Percona. MariaDB removed it,
  so drop the line from the MariaDB file.
- MariaDB calls the redo log `innodb_log_file_size`; MySQL 8.4 uses
  `innodb_redo_log_capacity`. Do not copy one into the other.

---

## 5. Build and load the dataset

```bash
go build -o dbstress ./cmd/dbstress
go build -o dbseed   ./cmd/dbseed

./dbseed -dir /var/tmp/csv \
         -tickets 3000000 -events 12000000 -payments 5000000 \
         -ledger 12000000 -logs 40000000 -facts 20000000 \
         -customers 1000000 -products 200000

ENGINE=mysql CSV_DIR=/var/tmp/csv PARALLEL=4 ./sql/load-data.sh
```

For MariaDB use `ENGINE=mariadb`. For Percona use `ENGINE=mysql`.

`load-data.sh` writes one log per table to `/var/tmp/ld-<table>.log` and stops
with an error if any of them is not empty. Check that column, not the console:
`LOAD DATA` warnings are easy to miss.

The loader is ordered on purpose:

1. tables with no secondary index,
2. reference rows,
3. two waves of four parallel `LOAD DATA` sessions,
4. then keys, foreign keys, CHECK and FULLTEXT.

Building an index once over a finished table is far cheaper than maintaining it
for every inserted row. Foreign keys are added with `foreign_key_checks=0`, which
keeps the `ALTER` in place. Without it, `ALTER TABLE p_ledger ADD FOREIGN KEY`
copies 12 million rows and takes more than ten minutes.

---

## 6. Run the battery

```bash
export DSN='stress:Stress2026@tcp(127.0.0.1:3306)/stressdb?parseTime=true&loc=UTC'
./scripts/engine-test.sh mysql-8.4.13 16 60
```

One folder per engine lands in `reports/<name>/`:

| File | Content |
|---|---|
| `system.txt` | version, cores, memory, table sizes, data directory size |
| `<scenario>.json` | raw result, machine readable |
| `<scenario>.txt` | the same result as printed |

Restart the server before a run so the buffer pool starts cold. Do not run two
engines at the same time. Do not run the sweep and the battery together.

**The workload writes.** Open tickets, payments, log lines and facts are added,
so the database grows during a run (the committed run ended at 16.5 GB). For a
fair comparison always start from a fresh load, and run the scenarios in the same
order.

---

## 7. Run the parameter sweep

```bash
# as root on the database host; use the folder of the engine you installed
ENGINE_DIR=config/params/mysql-8.4.13 WORKERS=8 SECS=40 OPTO=60s \
    ./scripts/param-sweep.sh
python3 scripts/param-compare.py mysql-8.4.13
```

The same two commands work for `percona-8.4.13` and `mariadb-11.4.13`; only the
folder name changes. Each engine has its own `config/params/<engine>/` with
`base.cnf`, one overlay per config and a `sweep.tsv` that lists the official
default of every value.

- Each `.cnf` in the folder is one config. `base.cnf` is the reference and is not
  run as an overlay.
- The script restarts `mysqld` per config, records the live variables in
  `variables.txt`, and restores `/etc/my.cnf` at the end.
- A folder that already has `summary.txt` is skipped, so an interrupted sweep can
  be continued.
- To add a parameter, drop in a new `.cnf` with a `[mysqld]` section, and add a
  row to `sweep.tsv` with the official default and the doc link.

Check the default **before** you test it. On this build:

```bash
mysqld --no-defaults --verbose --help | grep '^innodb-buffer-pool-size'
```

If the value you plan to set is already the default, the test cannot show a
gain. `PARAMETERS.md` has the full list.

---

## 8. Read the numbers without fooling yourself

1. **Same config twice gives 20-30% different numbers on this host.** The folder
   `reports/params/mysql-8.4.13/base` is exactly that: a second run of the
   baseline, 33% lower on ticketing. This difference is what "noise" means on
   these pages: no change to any setting. A change under 30% is not a result. Run
   three times and take the middle number.
2. **Errors of type `context deadline exceeded` are client timeouts**, not engine
   faults. The query was still running when the client gave up. Lower `-op-timeout`
   or raise it, but say which you used.
3. **A timeout pollutes the next operation.** Long reports hold CPU and I/O, so a
   scenario with timeouts measures the queue.
4. **Compare like with like.** Same workers, same seconds, same dataset size,
   same order of scenarios, cold start.
5. **Look at the tail.** p50 tells you about normal traffic, p99 about your
   slowest users. A p99 ten times p50 means lock waits or scans, not a slow engine.

---

## 9. Results that are safe to quote

| Scenario | MySQL 8.4.13, 16 workers, 15 GB | Note |
|---|---:|---|
| ticketing | 20.9 ops/s, 0 errors | writes 6-17 ms p50, FULLTEXT 2.3 s p50 |
| payments | 0.6 ops/s | driven by one unindexed JSON scan at 96 s |
| logs | 0.8 ops/s, 16 timeouts | write path fast, level count too slow |
| warehouse | 0.2 ops/s, 16 timeouts | star join and ROLLUP above 120 s |
| mixed | 0.3 ops/s, 12 timeouts | reports starve the writes |
| lock | 612.7 ops/s | deadlock and retry, p99 140 ms |

Three conclusions a DBA can act on:

- The write path is not the problem. Reports are.
- An indexed JSON generated column beats an unindexed JSON path by about **33x**
  (2.9 s against 96 s).
- `DELETE` over 40 million log rows holds the table for 31 s. Use `DROP PARTITION`.

---

## 10. Tuning: what the sweep validated

| Change | Effect | Verdict |
|---|---|---|
| `innodb_flush_log_at_trx_commit=2` | +57% on log writes | only on load or reporting hosts. Costs up to one second of commits |
| `innodb_buffer_pool_size` above 128 MB | not separable at 40 s | keep it, 128 MB cannot hold 15 GB |
| `innodb_flush_method=fsync` | ticket 36% and log 33% lower | keep `O_DIRECT` |
| `innodb_doublewrite=OFF` | ticket 51% lower | keep it on, also unsafe off |
| redo log 4 GB, temp tables 1 GB, binary log off, adaptive hash ON | this test cannot tell | do not ship them on this evidence |

Durability choices belong to the application owner, not to this test. Say the
cost in the change ticket: `flush_log_at_trx_commit=2` can lose the last second
of commits, `innodb_doublewrite=OFF` cannot recover a torn page, and
`disable_log_bin` removes point-in-time recovery and replication.

---

## 11. Per-engine notes

| Topic | MySQL 8.4 | Percona 8.4 | MariaDB 11.4 |
|---|---|---|---|
| Version line | 8.4 LTS | 8.4 LTS | **no 8.4**; 11.4 is the LTS |
| JSON column | `JSON` type, generated column indexed | same | `LONGTEXT` + `JSON_VALID` CHECK |
| JSON operators | `JSON_EXTRACT`, `JSON_UNQUOTE` | same | same, `->>` is **not** used here |
| Buffer pool instances | `innodb_buffer_pool_instances` | same | variable removed; do not set it |
| Redo log | `innodb_redo_log_capacity` | same | `innodb_log_file_size` |
| `innodb_io_capacity` default | 10000 | 10000 | 200 |
| `local_infile` | OFF by default, set ON | same | OFF by default, set ON |

The workload SQL is written to run on all three, so the same `dbstress` binary
measures them. Do not add MySQL-only syntax to a workload file: it then cannot be
compared with MariaDB.

---

## 12. Troubleshooting, from problems actually hit

| Symptom | Cause | Fix |
|---|---|---|
| `.rpm` download is an HTML page | host antivirus intercepts | use the official `.tar.xz` |
| `ERROR 2068: file request rejected` | client has no `--local-infile` | add `--local-infile=1` to the client, `local_infile=ON` on the server |
| `ERROR 3636: recursive query exceeds depth` | seeding `d_date` | `SET SESSION cte_max_recursion_depth = 2000` |
| `ALTER ... ADD FOREIGN KEY` runs for 30 min | it copies the table | `SET foreign_key_checks = 0` first, then it is in place |
| `DROP DATABASE` hangs | a killed `LOAD DATA` is rolling back | wait, or stop `mysqld`, wipe the data directory, initialize again |
| `Header page consists of zero bytes` | `mysqld` started during `--initialize` | stop all, wipe, initialize, then start |
| Tests hang with old queries after you kill `dbstress` | the server keeps running the statements the client sent | `KILL` them, or restart `mysqld` |
| `context deadline exceeded` in the report | one operation passed `-op-timeout` | expected on the big reports; raise or lower it on purpose |
| A sweep shows a 30% swing | the host's own run-to-run difference | repeat three times, take the middle number |
| Disk fills up | TSV plus tables plus redo | 30 GB free minimum |

Never use `pkill -f <pattern>` when the pattern also appears in your own command
line: it kills your session. Put the kill in a script file on the host.

---

## 13. Checklist for a repeatable comparison

1. Fresh install from the official tarball, empty data directory.
2. Same `/etc/my.cnf` except the variables an engine does not have.
3. Load the same TSV files with the same `PARALLEL`.
4. Restart the server, wait for the socket.
5. Run `scripts/engine-test.sh <name> 16 60`.
6. Copy `reports/<name>/` into the repository.
7. Run `python3 scripts/compare.py`, commit `RESULTS.md` with the reports.
8. Only then move to the next engine.

Cleanup between engines: stop `mysqld`, `rm -rf /var/lib/mysql/*`, replace
`/usr/local/mysql` with the next tarball, initialize, load, test. Keep the TSV
files in `/var/tmp/csv` so you do not generate them again.

---

## 14. Safety

- The suite only touches the `stressdb` database.
- `sql/03-reset.sql` drops that database.
- The load is real: bulk inserts, range deletes, full scans. Never point `DSN` at
  a production server.
- `load-data.sh` and the sweep need `root` on the host, and the sweep restarts
  `mysqld` several times. Run them on a lab host only.
