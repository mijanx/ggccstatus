Host: Linux 7.0.0-44-generic x86_64; fixture `no-repo-deep.json`; 10000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.44 | 0.29 | 0.59 | 0.12 | 0.06 | 0.06 | n/a | 16 | 0.09 |
| zig | 59 KB | 0.52 | 0.35 | 0.67 | 0.19 | 0.13 | 0.15 | n/a | 168 | 0.16 |
| rattle | 189 KB | 0.58 | 0.40 | 0.74 | 0.26 | 0.18 | 0.20 | n/a | 356 | 0.22 |
| blood-static | 212 KB | 0.59 | 0.41 | 0.77 | 0.27 | 0.18 | 0.21 | n/a | 264 | 0.21 |
| blood-default | 174 KB | 0.74 | 0.54 | 0.95 | 0.42 | 0.30 | 0.36 | n/a | 2120 | 0.36 |
