// Compare the C, C++ and assembly ports with the Zig program's own code, all linked into this one process.
// Usage: cross_check random SEED COUNT | codepoints FROM TO
// Everything the ports read or write ends at a page that can't be touched, so going past the end crashes.
#include "system.h"
#include <stdio.h>
#include <sys/mman.h>

line_function line_zig, line_c, line_cpp, line_asm;
static const struct { const char *name; line_function *line; } ports[] = {
    {"c", line_c}, {"cpp", line_cpp},
#ifndef NO_ASM
    {"asm", line_asm},
#endif
};
enum { PORTS = sizeof ports / sizeof *ports };

static u64 state;
static u64 next(void) {  // splitmix64
    u64 z = state += 0x9E3779B97F4A7C15;
    z = (z ^ z >> 30) * 0xBF58476D1CE4E5B9;
    z = (z ^ z >> 27) * 0x94D049BB133111EB;
    return z ^ z >> 31;
}
static u32 below(u32 n) { return (u32)((next() >> 32) * n >> 32); }
static bool chance(u32 percent) { return below(100) < percent; }
#define PICK(array) (array)[below(sizeof(array) / sizeof *(array))]

/// Memory of `size` bytes whose end is the start of a forbidden page.
static u8 *guarded(size_t size) {
    size_t pages = (size + 4095) / 4096 * 4096;
    u8 *at = mmap(0, pages + 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (at == MAP_FAILED || mprotect(at + pages, 4096, PROT_NONE)) { perror("mmap"); _exit(2); }
    return at + pages - size;
}

enum { MOST_JSON = 1 << 19 };
static char *doc;  // not a large array here: that would lie behind the assembly's tables and hide a read past their end
static size_t length;
static const i64 NOW = 1796341000;

static void add_bytes(const void *from, size_t size) { if (length + size < MOST_JSON) { memcpy(doc + length, from, size); length += size; } }
static void add(const char *text) { add_bytes(text, strlen(text)); }

static const char *numbers[] = {"0", "-0", "5", "23.5", "23.49", "49.5", "79.4999", "100", "99.5", "250", "-1", "1e2", "1.5E1", "5e-1", "1e999", "-1e999", "1e-999",
    "0.49999999999999994", "0.5", "123456789012345678901234567890e-28", "0.00000000000000000000000012e25", "1e15", "1e15000", "999999999999999.5",
    "1000000000000001", "1.796355e9", "17963550000e-1", "1e12", "1000000000001", "01", "1e+3", "1e-2", "3293507", "9007199254740993", "4.35e1", "null",
    "true", "\"7\"", "[1]", "{}", "18446744073709551616", "9999999999999999999", "9999999999999999999e-18", "9223372036854775809e-17", "1e308", "17e307", "18e307",
    "2e308", "1e400", "1e401", "1e-400", "1e-401", "1e22", "1e23", "123e-23", "123e-22", "5e-324", "1e99999999999",
    "59999", "60000", "3599999", "3600000", "86399999", "86400000", "86400999"};
static const char *bad_numbers[] = {"1.", ".5", "-", "1e", "+1", "1.5.2", "12a", "--1", "1e+", "0x1", "1:", "tr\"ue", "nu[ll", ""};
static const char *words[] = {"a", "main", "/", "/", "\\\\", "\\/", " ", "é", "项", "😀", "\\u00e9", "\\ud83d\\ude00", "\\ud83d", "\\udc00x", "\\u202e", "\\u0000", "\\u001b[31m",
    "\\n", "\\t", "\\b", "\\f", "\\r", "\\\"", "\xE2\x80\x8B", ".claude", ".claude-", "feature", "-", "\\uD83Dx", "e\xCC\x81", "\x07", "~", "\xff", "\xe2\x80", "\xc2", "\xed\xa0\x80",
    "\xf0\x82\x82\xac", "\xe0\x81\x81", "\xe0\x9f\xbf", "\xf4\x90\x80\x80", "\xf0\x9f\x98", "\\uffff", "\\uDBFF\\uDFFF", "\\ud800\\u0041", "\x1b", "\x1b[", "\xe2\x9c\x85", "home", "user"};
static const char *paths[] = {"/home/user", "/home/user/", "/home/user/src/ggccstatus", "/home/user/a-rather-long-directory-name/deeply-nested-directory/final-component", "/",
    "//", "///", "/home/username/x", "/srv", "relative/path", "/a/b/c/d/e/f/g", "/项目/目录/", "", "/x//y//"};

static void add_text(void) {
    static const u32 sizes[] = {0, 1, 2, 3, 5, 9, 30, 4, 4, 12};
    u32 size = chance(2) ? 700 : PICK(sizes), kinds = chance(50) ? 8 : sizeof words / sizeof *words;
    if (chance(1)) { static const char *bad[] = {"\"\\u12\"", "\"\\q\"", "\"a", "\"\\uD83D\\u00\"", "\"\\", "\"\\u", "\"\\ud83d\\u", "\"\\ud83d\\uzzzz\""}; add(PICK(bad)); return; }
    add("\"");
    while (size--) add(words[below(kinds)]);
    add("\"");
}
static void add_path(void) { if (chance(30)) { add_text(); return; } add("\""); add(PICK(paths)); add("\""); }
static void add_number(void) {
    char text[80];
    u32 kind = below(100);
    if (kind < 1) { add(PICK(bad_numbers)); return; }
    if (kind < 40) { add(PICK(numbers)); return; }
    if (kind < 65) snprintf(text, sizeof text, "%u", below(101));
    else if (kind < 75) snprintf(text, sizeof text, "%.*g", 1 + (int)below(17), below(1010000) / 10000.0);
    else if (kind < 82) snprintf(text, sizeof text, "%u.5", below(101));
    else if (kind < 88) snprintf(text, sizeof text, "%llu", (unsigned long long)(next() >> below(64)));
    else {
        int n = 0, digits = 1 + (int)below(24);
        for (; n < digits; n++) text[n] = (char)('0' + below(10));
        if (chance(60)) { text[n++] = '.'; for (int i = 1 + (int)below(24); i--;) text[n++] = (char)('0' + below(10)); }
        text[n] = 0;
        if (chance(60)) sprintf(text + n, "%c%s%u", chance(50) ? 'e' : 'E', chance(60) ? "-" : chance(50) ? "+" : "", below(45));
    }
    add(text);
}
static void add_reset(void) {
    static const i64 near[] = {0, 0, 60, 3600, 86400, 9000, 18000, 18060, 302400, 604800, 604860};
    char text[40];
    if (chance(15)) { add_number(); return; }
    i64 left = chance(50) ? PICK(near) + below(261) - 130 : (i64)below(chance(50) ? 18100 : 700000) - 100;
    snprintf(text, sizeof text, chance(80) ? "%lld" : "%lld.%u", (long long)(NOW + left), below(1000));
    add(text);
}
static void add_junk(int depth) {
    u32 kind = below(7);
    if (kind == 0 && depth < 18) { add("["); for (u32 i = below(3); i--;) { add_junk(depth + 1); if (i) add(","); } add("]"); }
    else if (kind == 1 && depth < 18) { add("{"); for (u32 i = below(3); i--;) { add("\"k\":"); add_junk(depth + 1); if (i) add(","); } add("}"); }
    else if (kind == 2) { int deep = 12 + (int)below(6); for (int i = 0; i < deep; i++) add("["); for (int i = 0; i < deep; i++) add("]"); }
    else if (kind == 3) { static const char *odd[] = {"null", "true", "false", "[}", "{\"a\":[1,{]}}", "[\"]\"]", "[\"\\\"]\"]", "[\"\\\\\"]"}; add(PICK(odd)); }
    else if (kind < 5) add_text();
    else add_number();
}

struct member { const char *name; void (*add)(void); };
static void add_object(const struct member *members, u32 count) {
    static const char *spaces[] = {"", "", "", " ", "\r\n\t"};
    const char *space = PICK(spaces);
    if (chance(5)) { add_junk(0); return; }
    bool is_first = true;
    add("{"); add(space);
    u32 start = below(count);
    for (u32 i = 0; i < count; i++) {
        const struct member *m = &members[(start + i) % count];
        for (u32 times = chance(12) ? 0 : chance(10) ? 2 : 1; times--;) {
            if (!is_first) { add(space); add(","); add(space); }
            is_first = false;
            add("\""); add(m->name); add("\""); add(space); add(":"); add(space);
            if (chance(4)) add_junk(0); else m->add();
        }
        if (chance(6)) {
            static const char *near[] = {"used_percentages", "used_percentag", "i", "idx", "Cwd", "cw", "versio\\u006e", "", "five_hours", "leve", "branches", "\\\"", "total_lines", "\xff"};
            if (!is_first) add(",");
            is_first = false;
            add("\"");
            if (below(4000)) add(PICK(near));
            else {  // one of ours and then 256 letters or a multiple, so that the last byte of the length is right
                static char letters[256];
                memset(letters, 'x', sizeof letters);
                add(m->name);
                for (u32 times = 1 + below(1500); times--;) add_bytes(letters, sizeof letters);
            }
            add("\":"); add_junk(0);
        }
    }
    add(space); add("}");
}
#define OBJECT(name, ...) static void name(void) { static const struct member members[] = {__VA_ARGS__}; add_object(members, sizeof members / sizeof *members); }
OBJECT(add_window, {"used_percentage", add_number}, {"resets_at", add_reset})
OBJECT(add_limits, {"five_hour", add_window}, {"seven_day", add_window})
OBJECT(add_model, {"id", add_text}, {"display_name", add_text})
OBJECT(add_effort, {"level", add_text})
OBJECT(add_workspace, {"current_dir", add_path})
OBJECT(add_worktree, {"branch", add_text})
OBJECT(add_cost, {"total_lines_added", add_number}, {"total_lines_removed", add_number}, {"total_duration_ms", add_number})
OBJECT(add_context, {"used_percentage", add_number})
static void add_worktree_or_null(void) { if (chance(25)) add_worktree(); else add("null"); }
OBJECT(add_root, {"cwd", add_path}, {"version", add_text}, {"model", add_model}, {"effort", add_effort}, {"workspace", add_workspace},
       {"worktree", add_worktree_or_null}, {"cost", add_cost}, {"context_window", add_context}, {"rate_limits", add_limits})

static u8 *in_end, *outs[PORTS + 1], *home_end, *config_end, *branch_end;

static struct slice outside(u8 *end, size_t most) {
    size_t n = 0;
    if (chance(20)) return (struct slice){end, 0};
    if (chance(50)) {
        const char *path = PICK(paths);
        n = strlen(path);
        memcpy(end - n, path, n);
        return (struct slice){end - n, n};
    }
    // Raw bytes, as a variable or a HEAD file can have them.
    u8 text[MOST_PATH];
    u32 pieces = chance(3) ? 600 : below(24), kinds = chance(50) ? 8 : sizeof words / sizeof *words;
    if (chance(40)) { memcpy(text, "/h/.claude-", 11); n = below(12); }
    while (pieces--) {
        const char *word = words[below(kinds)];
        size_t size = strlen(word);
        if (n + size > most) break;
        memcpy(text + n, word, size);
        n += size;
    }
    memcpy(end - n, text, n);
    return (struct slice){end - n, n};
}

static u64 compared, malformed;
static bool compare(const u8 *json, size_t size, const struct options *o, const struct around *a) {
    size_t want = line_zig(json, size, o, a, outs[PORTS]);
    compared++;
    malformed += memmem(outs[PORTS], want, "!json", 5) != 0;
    for (int p = 0; p < PORTS; p++) {
        size_t got = ports[p].line(json, size, o, a, outs[p]);
        if (got == want && memcmp(outs[p], outs[PORTS], want) == 0) continue;
        printf("FAIL %s differs in case %llu\n  json: %.*s\n  columns %u, lines %u, colour %u, bar %u, padding %u, ascii %u, bad %u, segments %#x, no_colour %u\n  home %.*s\n  config %.*s\n  branch %.*s\n  zig:  %.*s  port: %.*s",
               ports[p].name, (unsigned long long)compared, (int)size, (const char *)json, a->columns, o->lines, o->colour, o->bar, o->padding, o->ascii, o->is_bad, o->segments, a->no_colour,
               (int)a->home.size, (const char *)a->home.at, (int)a->config.size, (const char *)a->config.at, (int)a->branch.size, (const char *)a->branch.at,
               (int)want, (const char *)outs[PORTS], (int)(got > MOST_OUTPUT ? 0 : got), (const char *)outs[p]);
        return false;
    }
    return true;
}

static bool random_case(void) {
    length = 0;
    if (chance(3)) add("\xEF\xBB\xBF");
    if (chance(3)) add(" \r\n\t");
    add_root();
    if (chance(2)) add(chance(50) ? "\n" : " x");
    if (chance(8)) length = below((u32)length + 1);
    else if (chance(9) && length) {
        static const char harm[] = "\"{}[]:,\\0a\x00\xff\xe2\n";
        doc[below((u32)length)] = harm[below(sizeof harm - 1)];
    } else if (chance(2)) { length = below(300); for (size_t i = 0; i < length; i++) doc[i] = (char)next(); }
    u8 *json = in_end - length;
    memcpy(json, doc, length);
    struct options o = {.lines = chance(70) ? 1 : 2, .colour = (u8)below(5), .bar = chance(20) ? 0 : (u8)(4 + below(13)), .padding = chance(50) ? 0 : (u8)below(9),
                        .ascii = chance(30), .is_bad = chance(15), .segments = chance(60) ? ALL_SEGMENTS : below(ALL_SEGMENTS + 1)};
    struct around a = {.now = chance(3) ? 0 : NOW, .columns = chance(10) ? 1 + below(99999) : chance(40) ? 1 + below(60) : 1 + below(260), .no_colour = chance(30),
                       .home = outside(home_end, MOST_PATH), .config = outside(config_end, MOST_PATH), .branch = outside(branch_end, 128)};
    return compare(json, length, &o, &a);
}

/// Every character, 30 times over: as the branch, and as an escape and as itself in the JSON.
static bool code_point(u32 c) {
    u8 encoded[4];
    int n = c < 0x80 ? 1 : c < 0x800 ? 2 : c < 0x10000 ? 3 : 4;
    if (n == 1) encoded[0] = (u8)c;
    else { for (int i = n; --i;) encoded[i] = 0x80 | (c >> 6 * (n - 1 - i) & 0x3F); encoded[0] = (u8)(0xF00 >> n | c >> 6 * (n - 1)); }
    char text[64];
    length = 0;
    add("{\"cwd\":\"/");
    for (int i = 0; i < 30; i++) add_bytes(encoded, (size_t)n);
    add("\",\"model\":{\"display_name\":\"");
    if (c < 0x10000) snprintf(text, sizeof text, "\\u%04x", c);
    else snprintf(text, sizeof text, "\\u%04X\\u%04X", 0xD800 + ((c - 0x10000) >> 10), 0xDC00 + ((c - 0x10000) & 0x3FF));
    for (int i = 0; i < 20; i++) add(text);
    add("\"}}");
    u8 *json = in_end - length, *branch = branch_end - 1 - 30 * n;
    memcpy(json, doc, length);
    branch[0] = '|';
    for (int i = 0; i < 30; i++) memcpy(branch + 1 + i * n, encoded, (size_t)n);
    struct options o = {.lines = 1, .bar = 8, .segments = ALL_SEGMENTS};
    struct around a = {.now = 1, .columns = 200, .no_colour = 1, .home = {home_end, 0}, .config = {config_end, 0}, .branch = {branch, (size_t)(1 + 30 * n)}};
    return compare(json, length, &o, &a);
}

int main(int count, char **arguments) {
    if (count != 4) { fputs("usage: cross_check random SEED COUNT | codepoints FROM TO\n", stderr); return 2; }
    doc = (char *)guarded(MOST_JSON); in_end = guarded(MOST_JSON) + MOST_JSON;
    home_end = guarded(MOST_PATH) + MOST_PATH; config_end = guarded(MOST_PATH) + MOST_PATH; branch_end = guarded(128) + 128;
    for (int i = 0; i <= PORTS; i++) outs[i] = guarded(MOST_OUTPUT);
    u64 a = strtoull(arguments[2], 0, 0), b = strtoull(arguments[3], 0, 0);
    bool good = PORTS > 0;
    if (arguments[1][0] == 'r') {
        state = a * 1000003;
        for (u64 i = 0; good && i < b; i++) good = random_case();
    } else for (u64 c = a; good && c < b; c++) if (c < 0xD800 || c > 0xDFFF) good = code_point((u32)c);
    printf("%s %s %s %s: %llu lines (%llu with !json) equal in zig", good ? "ok  " : "FAIL", arguments[1], arguments[2], arguments[3], (unsigned long long)compared - !good, (unsigned long long)malformed);
    for (int p = 0; p < PORTS; p++) printf(", %s", ports[p].name);
    puts("");
    return !good;
}
