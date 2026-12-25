Host: Linux 7.0.0-44-generic x86_64; fixture `no-repo-deep.json`; 10000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.41 | 0.25 | 0.46 | 0.09 | 0.05 | 0.07 | n/a | 16 | 0.09 |
| zig | 59 KB | 0.49 | 0.31 | 0.54 | 0.18 | 0.11 | 0.16 | n/a | 168 | 0.18 |
| rattle | 189 KB | 0.55 | 0.35 | 0.61 | 0.24 | 0.15 | 0.21 | n/a | 356 | 0.24 |
| blood-static | 212 KB | 0.55 | 0.35 | 0.61 | 0.24 | 0.15 | 0.22 | n/a | 264 | 0.24 |
| blood-default | 174 KB | 0.72 | 0.47 | 0.78 | 0.39 | 0.26 | 0.37 | n/a | 2120 | 0.39 |
