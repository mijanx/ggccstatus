Host: Windows 11 AMD64; fixture `01-plain-rl-ctx-prompted-cache.json`; 1000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 3 KB | 32.46 | 26.27 | 96.30 | 5.20 | 3.62 | 0.00 | 8.0 | 3336 | 26.71 |
| ggccstatus | 118 KB | 32.68 | 27.30 | 96.14 | 4.98 | 3.77 | 0.00 | 8.2 | 3536 | 29.15 |
| previous | 9484 KB | 52.23 | 45.00 | 118.61 | 24.25 | 21.38 | 15.62 | 79.8 | 10216 | 312.78 |
