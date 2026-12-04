Host: Windows 2025Server AMD64; fixture `in-repo.json`; 1000 interleaved runs per candidate and mode; 10 cold runs.

| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |
|---|---|---|---|---|---|---|---|---|---|---|
| empty | 3 KB | 39.60 | 31.33 | 47.99 | 3.87 | 2.97 | 0.00 | 5.9 | 2852 | 13.97 |
| ggccstatus | 118 KB | 39.77 | 31.85 | 47.92 | 4.16 | 3.25 | 0.00 | 6.6 | 3144 | 15.19 |
