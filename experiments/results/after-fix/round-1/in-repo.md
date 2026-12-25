Host: Linux 7.0.0-44-generic x86_64; fixture `in-repo.json`; 10000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.45 | 0.28 | 0.70 | 0.12 | 0.06 | 0.06 | n/a | 16 | 0.09 |
| zig | 59 KB | 0.49 | 0.31 | 0.74 | 0.15 | 0.09 | 0.11 | n/a | 172 | 0.13 |
| rattle | 189 KB | 0.54 | 0.35 | 0.81 | 0.21 | 0.13 | 0.15 | n/a | 336 | 0.18 |
| blood-static | 212 KB | 0.56 | 0.36 | 0.85 | 0.23 | 0.14 | 0.16 | n/a | 264 | 0.18 |
| blood-default | 174 KB | 0.71 | 0.48 | 1.06 | 0.39 | 0.26 | 0.32 | n/a | 2120 | 0.40 |
