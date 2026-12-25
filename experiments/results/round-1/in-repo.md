Host: Linux 7.0.0-44-generic x86_64; fixture `in-repo.json`; 10000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.41 | 0.26 | 0.45 | 0.10 | 0.05 | 0.07 | n/a | 16 | 0.09 |
| zig | 59 KB | 0.45 | 0.28 | 0.50 | 0.14 | 0.09 | 0.12 | n/a | 172 | 0.14 |
| rattle | 189 KB | 0.50 | 0.31 | 0.55 | 0.19 | 0.12 | 0.17 | n/a | 336 | 0.19 |
| blood-static | 212 KB | 0.51 | 0.31 | 0.56 | 0.20 | 0.12 | 0.18 | n/a | 264 | 0.20 |
| blood-default | 174 KB | 0.68 | 0.44 | 0.74 | 0.35 | 0.23 | 0.34 | n/a | 2120 | 0.36 |
