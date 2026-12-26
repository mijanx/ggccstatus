Host: Linux 7.0.0-44-generic x86_64; fixture `p.json`; 1000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.45 | 0.29 | 0.69 | 0.13 | 0.07 | 0.07 | n/a | 16 | 0.09 |
| c | 42 KB | 0.62 | 0.43 | 0.90 | 0.28 | 0.20 | 0.24 | n/a | 1600 | 0.24 |
| cpp | 58 KB | 1.05 | 0.71 | 1.62 | 0.72 | 0.46 | 0.62 | n/a | 3824 | 0.55 |
| noexc | 58 KB | 0.64 | 0.46 | 0.94 | 0.32 | 0.22 | 0.26 | n/a | 1612 | 0.26 |
