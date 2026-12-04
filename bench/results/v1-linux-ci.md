Host: Linux 7.0.0-1018-aws x86_64; fixture `in-repo.json`; 1000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.54 | 0.49 | 0.60 | 0.13 | 0.10 | 0.06 | n/a | 0 | 0.13 |
| ggccstatus | 59 KB | 0.63 | 0.59 | 0.69 | 0.21 | 0.18 | 0.14 | n/a | 0 | 0.24 |
