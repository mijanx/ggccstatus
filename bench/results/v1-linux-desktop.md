Host: Linux 7.0.0-44-generic x86_64; fixture `in-repo.json`; 1000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.40 | 0.26 | 0.95 | 0.10 | 0.05 | 0.07 | n/a | 20 | 0.08 |
| ggccstatus | 59 KB | 0.46 | 0.29 | 1.03 | 0.14 | 0.08 | 0.11 | n/a | 172 | 0.11 |
