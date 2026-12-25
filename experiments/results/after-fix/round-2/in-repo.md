Host: Linux 7.0.0-44-generic x86_64; fixture `in-repo.json`; 10000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.46 | 0.29 | 0.64 | 0.12 | 0.06 | 0.07 | n/a | 16 | 0.24 |
| zig | 59 KB | 0.51 | 0.32 | 0.69 | 0.16 | 0.10 | 0.11 | n/a | 172 | 0.32 |
| rattle | 189 KB | 0.56 | 0.36 | 0.75 | 0.21 | 0.13 | 0.16 | n/a | 336 | 0.42 |
| blood-static | 212 KB | 0.58 | 0.37 | 0.78 | 0.23 | 0.14 | 0.17 | n/a | 264 | 0.41 |
| blood-default | 174 KB | 0.74 | 0.51 | 0.97 | 0.41 | 0.26 | 0.34 | n/a | 2120 | 0.78 |
