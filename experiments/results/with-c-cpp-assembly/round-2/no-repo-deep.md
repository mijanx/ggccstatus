Host: Linux 7.0.0-44-generic x86_64; fixture `no-repo-deep.json`; 3000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.55 | 0.29 | 1.27 | 0.16 | 0.07 | 0.08 | n/a | 16 | 0.11 |
| zig | 59 KB | 0.65 | 0.38 | 1.44 | 0.25 | 0.14 | 0.18 | n/a | 168 | 0.18 |
| asm | 14 KB | 0.60 | 0.33 | 1.42 | 0.21 | 0.11 | 0.14 | n/a | 40 | 0.16 |
| c-static | 30 KB | 0.61 | 0.34 | 1.39 | 0.21 | 0.12 | 0.14 | n/a | 64 | 0.15 |
| cpp-static | 42 KB | 0.61 | 0.34 | 1.33 | 0.22 | 0.12 | 0.15 | n/a | 68 | 0.17 |
| c | 42 KB | 0.79 | 0.47 | 1.72 | 0.45 | 0.25 | 0.34 | n/a | 1596 | 0.31 |
| cpp | 58 KB | 1.60 | 0.80 | 2.92 | 1.21 | 0.57 | 1.00 | n/a | 3824 | 0.71 |
| rattle | 189 KB | 0.78 | 0.44 | 1.69 | 0.40 | 0.20 | 0.27 | n/a | 356 | 0.25 |
| blood-static | 212 KB | 0.77 | 0.45 | 1.73 | 0.37 | 0.20 | 0.26 | n/a | 264 | 0.25 |
| blood-default | 174 KB | 0.91 | 0.57 | 1.97 | 0.56 | 0.32 | 0.43 | n/a | 2056 | 0.43 |
