// The start of the C and C++ programs that are built without a C library, and the memory functions that compilers call.
#include <stddef.h>
#include <stdint.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;

// The compiler calls these by name. It must not turn their own loops into calls of themselves.
#define MEMORY __attribute__((used, optimize("no-tree-loop-distribute-patterns")))
typedef u64 any64 __attribute__((may_alias, aligned(1)));
typedef u32 any32 __attribute__((may_alias, aligned(1)));
typedef u16 any16 __attribute__((may_alias, aligned(1)));
typedef long long any128 __attribute__((vector_size(16), may_alias, aligned(1)));

// Every read comes before the write that could overlap it, so this is memmove too, for up to 32 bytes or for `to` before `from`.
MEMORY void *memmove(void *to_, const void *from_, size_t n) {
    u8 *to = to_; const u8 *from = from_;
    if (n >= 16) {
        any128 last = *(const any128 *)(from + n - 16);
        if (to <= from || to >= from + n) {
            u8 *end = to + n - 16;
            for (; to < end; to += 16, from += 16) *(any128 *)to = *(const any128 *)from;
            *(any128 *)end = last;
        } else {
            any128 first = *(const any128 *)from;
            for (size_t i = n; i > 16; i -= 16) *(any128 *)(to + i - 16) = *(const any128 *)(from + i - 16);
            *(any128 *)to = first;
        }
    } else if (n >= 8) {
        u64 a = *(const any64 *)from, b = *(const any64 *)(from + n - 8);
        *(any64 *)to = a; *(any64 *)(to + n - 8) = b;
    } else if (n >= 4) {
        u32 a = *(const any32 *)from, b = *(const any32 *)(from + n - 4);
        *(any32 *)to = a; *(any32 *)(to + n - 4) = b;
    } else if (n >= 2) {
        u16 a = *(const any16 *)from, b = *(const any16 *)(from + n - 2);
        *(any16 *)to = a; *(any16 *)(to + n - 2) = b;
    } else if (n) *to = *from;
    return to_;
}
MEMORY void *memcpy(void *__restrict to, const void *__restrict from, size_t n) { return memmove(to, from, n); }
MEMORY void *memset(void *to, int value, size_t n) { for (size_t i = 0; i < n; i++) ((u8 *)to)[i] = (u8)value; return to; }
MEMORY int memcmp(const void *a_, const void *b_, size_t n) {
    const u8 *a = a_, *b = b_;
    for (size_t i = 0; i < n; i++) if (a[i] != b[i]) return a[i] - b[i];
    return 0;
}
MEMORY void *memchr(const void *in, int value, size_t n) {
    for (const u8 *p = in; n--; p++) if (*p == (u8)value) return (void *)p;
    return 0;
}
MEMORY size_t strlen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }

void program(int count, char **arguments, char **variables);
__asm__(".globl _start\n_start: xor %ebp, %ebp\n mov (%rsp), %rdi\n lea 8(%rsp), %rsi\n lea 16(%rsp,%rdi,8), %rdx\n and $-16, %rsp\n call program\n ud2\n");
