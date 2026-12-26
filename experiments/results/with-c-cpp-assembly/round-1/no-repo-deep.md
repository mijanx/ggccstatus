Host: Linux 7.0.0-44-generic x86_64; fixture `no-repo-deep.json`; 10000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.46 | 0.28 | 0.82 | 0.13 | 0.06 | 0.07 | n/a | 16 | 0.26 |
| zig | 59 KB | 0.55 | 0.33 | 0.94 | 0.21 | 0.13 | 0.16 | n/a | 168 | 0.24 |
| asm | 14 KB | 0.51 | 0.30 | 0.86 | 0.18 | 0.10 | 0.12 | n/a | 40 | 0.20 |
| c-static | 30 KB | 0.52 | 0.31 | 0.87 | 0.18 | 0.11 | 0.13 | n/a | 64 | 0.27 |
| cpp-static | 42 KB | 0.53 | 0.32 | 0.89 | 0.19 | 0.11 | 0.13 | n/a | 68 | 0.28 |
| c | 42 KB | 0.69 | 0.45 | 1.14 | 0.38 | 0.23 | 0.30 | n/a | 1596 | 0.50 |
| cpp | 58 KB | 1.41 | 0.73 | 2.15 | 1.08 | 0.51 | 0.88 | n/a | 3824 | 1.21 |
| rattle | 189 KB | 0.67 | 0.39 | 1.17 | 0.33 | 0.18 | 0.23 | n/a | 356 | 0.35 |
| blood-static | 212 KB | 0.67 | 0.40 | 1.13 | 0.31 | 0.18 | 0.23 | n/a | 264 | 0.39 |
| blood-default | 174 KB | 0.79 | 0.51 | 1.29 | 0.47 | 0.29 | 0.38 | n/a | 2056 | 0.60 |
