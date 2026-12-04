Host: Linux 7.0.0-1020-azure x86_64; fixture `01-plain-rl-ctx-prompted-cache.json`; 1000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 2 KB | 0.96 | 0.91 | 1.01 | 0.27 | 0.26 | 0.13 | n/a | 0 | 0.30 |
| spike | 7 KB | 1.02 | 0.96 | 1.07 | 0.32 | 0.30 | 0.17 | n/a | 0 | 0.35 |
