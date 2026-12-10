# Two checks that explain the sweep table

These are not parameter configs. They are two single runs, made after the three
sweeps finished, to answer one question: **is the 20-40% gap between the
baseline and every overlay caused by the parameter?**

| Run | What ran | ticket | log | dwh |
|---|---|---:|---:|---:|
| `tail-baseline/` | `base.cnf` only, fresh server start, after all three sweeps | **23.2 ops/s** | 0.2 | 0.2 |
| `tail-overlay/` | `base.cnf` + `80-ahash-on.cnf`, fresh start, straight after the baseline above | **24.3 ops/s** | - | - |

Inside the sweeps the same `80-ahash-on` overlay averaged 16.0 ops/s (runs of
15.98, and a range from 13.4 to 18.5), and the baseline averaged 22.3.

So the same configuration produced 24.3 and 13.4-17.9 ops/s on the same host,
the same data, the same 8 workers and the same 40 s window. The gap is not the
parameter. The likely cause is what the sweep leaves behind between configs: the
workload grows the tables and deletes log rows, and the virtual disk page cache
is shared. This test cannot separate those two.

The conclusion is in [PARAMETERS.md](../../../../PARAMETERS.md): this sweep can
show which value is a default, and it can confirm a setting you already know you
need. It cannot rank settings on this host.

Every file here is the raw `dbstress` output of the run named by its folder.
