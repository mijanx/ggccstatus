Host: Windows 11 AMD64; fixture `in-repo.json`; 1000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 3 KB | 30.54 | 27.32 | 52.65 | 4.89 | 3.70 | 0.00 | 7.4 | 3336 | 64.09 |
| ggccstatus | 118 KB | 31.01 | 27.16 | 50.09 | 4.91 | 3.68 | 0.00 | 8.0 | 3568 | 54.99 |
| previous | 9484 KB | 54.35 | 46.93 | 99.11 | 28.89 | 21.45 | 31.25 | 87.8 | 10716 | 614.97 |
