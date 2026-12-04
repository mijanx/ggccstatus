Host: Windows 11 AMD64; fixture `01-plain-rl-ctx-prompted-cache.json`; 1000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 3 KB | 33.45 | 26.64 | 97.58 | 5.37 | 3.96 | 0.00 | 8.2 | 3336 | 24.10 |
| spike | 68 KB | 32.74 | 27.36 | 98.67 | 4.82 | 3.60 | 0.00 | 7.5 | 3416 | 23.86 |
| whoami | 96 KB | 39.99 | 33.51 | 102.31 | 10.09 | 7.80 | 0.00 | 30.1 | 7280 | 40.07 |
| previous | 9484 KB | 52.05 | 45.30 | 119.15 | 24.32 | 20.92 | 15.62 | 80.1 | 10180 | 312.88 |
