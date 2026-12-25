Host: Linux 7.0.0-44-generic x86_64; fixture `no-repo-deep.json`; 10000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.45 | 0.29 | 0.65 | 0.11 | 0.06 | 0.07 | n/a | 16 | 0.08 |
| zig | 59 KB | 0.53 | 0.35 | 0.74 | 0.19 | 0.13 | 0.15 | n/a | 168 | 0.15 |
| rattle | 189 KB | 0.59 | 0.39 | 0.82 | 0.26 | 0.17 | 0.21 | n/a | 356 | 0.20 |
| blood-static | 212 KB | 0.61 | 0.39 | 0.84 | 0.27 | 0.17 | 0.21 | n/a | 264 | 0.23 |
| blood-default | 174 KB | 0.76 | 0.53 | 1.04 | 0.43 | 0.30 | 0.37 | n/a | 2120 | 0.35 |
