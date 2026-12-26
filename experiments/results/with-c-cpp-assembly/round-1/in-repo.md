Host: Linux 7.0.0-44-generic x86_64; fixture `in-repo.json`; 10000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.50 | 0.29 | 0.97 | 0.15 | 0.07 | 0.07 | n/a | 16 | 0.12 |
| zig | 59 KB | 0.55 | 0.31 | 0.99 | 0.19 | 0.10 | 0.12 | n/a | 172 | 0.18 |
| asm | 14 KB | 0.49 | 0.29 | 0.93 | 0.15 | 0.07 | 0.08 | n/a | 40 | 0.12 |
| c-static | 30 KB | 0.50 | 0.29 | 0.95 | 0.15 | 0.08 | 0.09 | n/a | 64 | 0.14 |
| cpp-static | 42 KB | 0.51 | 0.30 | 0.95 | 0.16 | 0.09 | 0.09 | n/a | 72 | 0.14 |
| c | 42 KB | 0.68 | 0.44 | 1.22 | 0.37 | 0.21 | 0.28 | n/a | 1600 | 0.29 |
| cpp | 58 KB | 1.45 | 0.73 | 2.30 | 1.10 | 0.54 | 0.87 | n/a | 3824 | 0.81 |
| rattle | 189 KB | 0.66 | 0.36 | 1.29 | 0.30 | 0.15 | 0.18 | n/a | 336 | 0.23 |
| blood-static | 212 KB | 0.66 | 0.38 | 1.26 | 0.29 | 0.16 | 0.19 | n/a | 264 | 0.24 |
| blood-default | 174 KB | 0.80 | 0.50 | 1.44 | 0.46 | 0.26 | 0.35 | n/a | 2056 | 0.38 |
