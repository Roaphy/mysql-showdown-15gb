# Reports

One folder per engine (or per configuration). Each folder holds what
`scripts/engine-test.sh` wrote:

| File | Content |
|---|---|
| `system.txt` | server version, cores, memory, table sizes, data directory size |
| `ticket.json` … `analytics.json` | the raw result of one scenario |
| `ticket.txt` … `analytics.txt` | the same result as it was printed |

`python3 scripts/compare.py` reads every folder and writes `RESULTS.md` at the
top of the repository.

`reports/params/<engine>/<config>/` is the same layout for one parameter value:
`variables.txt` (what the server really had), `overlay.cnf` (what was added),
`summary.txt` (run settings) and one JSON per scenario. The folder `base` in
`reports/params/mysql-8.4.13/` is the baseline measured a second time; keep it,
it is the noise check.

Rules for a fair comparison:

1. Same host, same `my.cnf` values, same 4 vCPU and memory.
2. Same dataset: load the TSV files from `dbseed` with `sql/load-data.sh`.
3. Same binary of `dbstress`, same worker count, same duration.
4. The data directory is empty before each load. Never reuse a datadir across
   engines.
5. `lock` is a deadlock probe. A high error count there is expected only if the
   engine does not handle the deadlock; dbstress counts 1213 as success.
