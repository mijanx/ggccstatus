Host: Linux 7.0.0-44-generic x86_64; fixture `in-repo.json`; 3000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.51 | 0.31 | 1.18 | 0.15 | 0.07 | 0.08 | n/a | 16 | 0.13 |
| zig | 59 KB | 0.56 | 0.36 | 1.25 | 0.19 | 0.11 | 0.12 | n/a | 172 | 0.15 |
| asm | 14 KB | 0.51 | 0.31 | 1.11 | 0.15 | 0.08 | 0.09 | n/a | 40 | 0.11 |
| c-static | 30 KB | 0.52 | 0.32 | 1.15 | 0.16 | 0.09 | 0.09 | n/a | 64 | 0.11 |
| cpp-static | 42 KB | 0.53 | 0.31 | 1.16 | 0.16 | 0.09 | 0.10 | n/a | 72 | 0.13 |
| c | 42 KB | 0.70 | 0.47 | 1.50 | 0.37 | 0.23 | 0.28 | n/a | 1600 | 0.27 |
| cpp | 58 KB | 1.51 | 0.82 | 2.69 | 1.12 | 0.57 | 0.91 | n/a | 3824 | 0.88 |
| rattle | 189 KB | 0.68 | 0.40 | 1.60 | 0.30 | 0.16 | 0.19 | n/a | 336 | 0.23 |
| blood-static | 212 KB | 0.69 | 0.41 | 1.51 | 0.29 | 0.17 | 0.20 | n/a | 264 | 0.25 |
| blood-default | 174 KB | 0.82 | 0.53 | 1.77 | 0.47 | 0.30 | 0.37 | n/a | 2056 | 0.39 |
