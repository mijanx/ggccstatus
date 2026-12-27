// What the C and the C++ port need from Linux. Two builds: with the system's C library, or, with -DNO_LIBC, with
// nothing but system calls and start.c, as the Zig program does it. Every sys_ function returns -errno when it fails.
#pragma once
#ifndef _GNU_SOURCE
#define _GNU_SOURCE  // for statx
#endif
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int64_t i64;

enum { NO_ENTRY = -2, INTERRUPTED = -4, TRY_AGAIN = -11, NOT_A_DIRECTORY = -20 };
enum { NO_AUTOMOUNT = 0x800, EMPTY_PATH = 0x1000, HERE = -100, OPEN_SAFELY = 0x800 | 0x80000 | 0x100 };  // O_NONBLOCK, O_CLOEXEC, O_NOCTTY
enum { KIND = 0170000, FOLDER = 0040000, REGULAR = 0100000 };

// The start of struct statx, whose whole size is 256 bytes.
struct file_status {
    u32 mask, block; u64 attributes; u32 links, uid, gid; u16 mode, spare; u64 inode, size; u8 rest[208];
};
struct poll_entry { int fd; short events, revents; };

#ifdef NO_LIBC

static inline long sys(long number, long a, long b, long c, long d, long e) {
    register long r10 __asm__("r10") = d;
    register long r8 __asm__("r8") = e;
    long result;
    __asm__ volatile("syscall" : "=a"(result) : "a"(number), "D"(a), "S"(b), "d"(c), "r"(r10), "r"(r8) : "rcx", "r11", "memory");
    return result;
}
static inline long sys_read(int fd, void *to, size_t size) { return sys(0, fd, (long)to, (long)size, 0, 0); }
static inline long sys_write(int fd, const void *from, size_t size) { return sys(1, fd, (long)from, (long)size, 0, 0); }
static inline void sys_close(int fd) { sys(3, fd, 0, 0, 0, 0); }
static inline bool sys_is_terminal(int fd) { u64 settings[8]; return sys(16, fd, 0x5401, (long)settings, 0, 0) == 0; }
static inline u32 sys_user(void) { return (u32)sys(107, 0, 0, 0, 0, 0); }
static inline i64 sys_time(void) { i64 time[2]; return sys(228, 0, (long)time, 0, 0, 0) ? 0 : time[0]; }
static inline long sys_open(const char *path) { return sys(257, HERE, (long)path, OPEN_SAFELY, 0, 0); }
static inline long sys_poll(struct poll_entry *entry) { return sys(271, (long)entry, 1, 0, 0, 8); }
static inline long sys_status(int fd, const char *path, int flags, u32 mask, struct file_status *to) {
    return sys(332, fd, (long)path, flags, mask, (long)to);
}
__attribute__((noreturn)) static inline void sys_exit(void) { for (;;) sys(231, 0, 0, 0, 0, 0); }

#else  // The same with the C library.

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/stat.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#include <stdlib.h>

static inline long sys_read(int fd, void *to, size_t size) { long n = read(fd, to, size); return n < 0 ? -errno : n; }
static inline long sys_write(int fd, const void *from, size_t size) { long n = write(fd, from, size); return n < 0 ? -errno : n; }
static inline void sys_close(int fd) { close(fd); }
static inline bool sys_is_terminal(int fd) { return isatty(fd); }
static inline u32 sys_user(void) { return geteuid(); }
static inline i64 sys_time(void) { struct timespec now; return clock_gettime(CLOCK_REALTIME, &now) ? 0 : now.tv_sec; }
static inline long sys_open(const char *path) { int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOCTTY); return fd < 0 ? -errno : fd; }
static inline long sys_poll(struct poll_entry *entry) { int n = ppoll((struct pollfd *)entry, 1, 0, 0); return n < 0 ? -errno : n; }
static inline long sys_status(int fd, const char *path, int flags, u32 mask, struct file_status *to) {
    return statx(fd, path, flags, mask, (struct statx *)to) ? -errno : 0;
}
__attribute__((noreturn)) static inline void sys_exit(void) { _exit(0); }

#ifndef NO_MAIN
#ifdef __cplusplus
extern "C"
#endif
void program(int count, char **arguments, char **variables);
int main(int count, char **arguments, char **variables) { program(count, arguments, variables); return 0; }
#endif
#endif

// ---- the one call that every port has, for ../c-cpp-assembly/cross_check.c ----

enum colour { AUTOMATIC, SIXTEEN, C256, TRUE_COLOUR, NO_COLOUR };  // in the order of src/render.zig
enum segment { CTX, FIVE, WEEK, MODEL, EFFORT, PROFILE, CWD, BRANCH, LINES, ELAPSED, VERSION };
enum { ALL_SEGMENTS = (1 << 11) - 1, MOST_OUTPUT = 4096, MOST_INPUT = 65536, MOST_PATH = 1024 };

struct options { u8 lines, colour, bar, padding, ascii, no_git, is_bad, unused; u32 segments; };
struct slice { const u8 *at; size_t size; };
struct around { i64 now; u32 columns; u32 no_colour; struct slice home, config, branch; };

/// JSON in, line out. `to` has room for MOST_OUTPUT bytes. A branch in the JSON goes before the one in `around`.
typedef size_t line_function(const u8 *json, size_t size, const struct options *options, const struct around *around, u8 *to);
