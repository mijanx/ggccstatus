| Scenario | System calls | Distinct | Paths examined | Result |
|---|---|---|---|---|
| in-repo | 15 | 10 | 4 | ok |
| subdirectory | 17 | 10 | 6 | ok |
| linked-worktree | 19 | 10 | 6 | ok |
| git-dir-env | 14 | 10 | 3 | ok |
| no-repository | 11 | 8 | 2 | ok |
| no-git-flag | 8 | 6 | 0 | ok |
| all-flags | 15 | 10 | 4 | ok |
| bad-flag | 15 | 10 | 4 | ok |
| malformed | 8 | 6 | 0 | ok |
| empty-stdin | 7 | 6 | 0 | ok |
| oversized | 2040 | 6 | 0 | ok |
| version | 5 | 4 | 0 | ok |
| terminal-stdin | 6 | 5 | 0 | ok |
| nonblocking-stdin | 17 | 11 | 4 | ok |

Calls seen across all scenarios: close, execve, exit_group, geteuid, ioctl, openat, ppoll, prlimit64, read, statx, write.
On the allowlist but not used by any scenario: clock_gettime.
