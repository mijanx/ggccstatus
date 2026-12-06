Host: Linux 7.0.0-44-generic x86_64; fixture `no-repo-deep.json`; 1000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.56 | 0.26 | 1.07 | 0.14 | 0.06 | 0.07 | n/a | 20 | 0.14 |
| ggccstatus | 59 KB | 0.68 | 0.34 | 1.25 | 0.24 | 0.12 | 0.17 | n/a | 172 | 0.27 |
