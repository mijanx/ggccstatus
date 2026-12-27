// The ggccstatus status line in C: a port of src/*.zig, Linux only, with the same functions in the same order.
// An experiment. Nothing here checks bounds at run time, as Zig's safe build does; see RESULT.md for the tests.
#include "system.h"

typedef struct slice slice;
#define S(literal) ((slice){(const u8 *)(literal), sizeof(literal) - 1})
enum { MISSING = -1 };

static bool equal(slice a, slice b) { return a.size == b.size && memcmp(a.at, b.at, a.size) == 0; }
static bool starts(slice a, slice b) { return a.size >= b.size && memcmp(a.at, b.at, b.size) == 0; }
static slice from(slice a, size_t start) { return (slice){a.at + start, a.size - start}; }
static slice first_of(slice a, size_t size) { return (slice){a.at, size}; }

// ---- the JSON scanner: one pass, no allocation (src/scan.zig) ----

// `size` stays 0 until the closing quote was read, so a string that breaks off counts as missing.
#define TEXT(capacity) struct { size_t size; bool is_cut; u8 at[capacity]; }
#define SLICE(text) ((slice){(text).at, (text).size})

struct input {
    i64 ctx, five, five_reset, week, week_reset, added, removed, duration;  // MISSING, or 0 and more
    bool malformed;
    TEXT(48) model_name; TEXT(48) model_id; TEXT(8) effort; TEXT(24) version;
    TEXT(1024) cwd; TEXT(1024) workspace; TEXT(128) branch;
};

typedef struct { const u8 *at, *end; } scanner;
typedef bool handler(void *context, scanner *s, slice key, int depth);
enum { MOST_DEPTH = 16 };
#define TRY(condition) do { if (!(condition)) return false; } while (0)

static bool is_space(u8 c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r'; }
static bool is_digit(u8 c) { return c >= '0' && c <= '9'; }
static int peek(scanner *s) { return s->at < s->end ? *s->at : -1; }
static void skip_space(scanner *s) { while (s->at < s->end && is_space(*s->at)) s->at++; }
static bool expect(scanner *s, u8 c) { TRY(peek(s) == c); s->at++; return true; }

/// The raw bytes between the quotes. A key written with escapes never matches one of ours.
static bool raw_string(scanner *s, slice *out) {
    TRY(expect(s, '"'));
    const u8 *start = s->at;
    for (; s->at < s->end; s->at++) {
        if (*s->at == '"') {
            *out = (slice){start, (size_t)(s->at - start)};
            s->at++;
            return true;
        }
        if (*s->at == '\\') TRY(++s->at < s->end);
    }
    return false;
}

/// Skip any value. Brackets are only counted: lenient about what is inside, strict about depth and the end.
static bool skip_value(scanner *s, int depth) {
    slice ignored;
    skip_space(s);
    int c = peek(s);
    if (c == '"') return raw_string(s, &ignored);
    if (c == '{' || c == '[') {
        int nest = 0;
        while (s->at < s->end) {
            switch (*s->at) {
                case '"': TRY(raw_string(s, &ignored)); continue;
                case '{': case '[': TRY(depth + ++nest <= MOST_DEPTH); break;
                case '}': case ']': if (--nest == 0) { s->at++; return true; } break;
            }
            s->at++;
        }
        return false;
    }
    const u8 *start = s->at;
    for (; s->at < s->end; s->at++) {
        u8 d = *s->at;
        if (d == ',' || d == '}' || d == ']' || is_space(d)) break;
        TRY(d != '"' && d != '{' && d != '[' && d != ':');
    }
    return s->at != start;
}

/// Give every member of an object to `on`, which must consume the value. Anything else is skipped.
static inline __attribute__((always_inline)) bool object(scanner *s, int depth, void *context, handler *on) {
    skip_space(s);
    if (peek(s) != '{') return skip_value(s, depth);
    TRY(depth < MOST_DEPTH);
    s->at++;
    skip_space(s);
    if (peek(s) == '}') { s->at++; return true; }
    for (;;) {
        slice key;
        skip_space(s);
        TRY(raw_string(s, &key));
        skip_space(s);
        TRY(expect(s, ':'));
        skip_space(s);
        TRY(on(context, s, key, depth + 1));
        skip_space(s);
        int c = peek(s);
        s->at++;
        if (c == '}') return true;
        TRY(c == ',');
    }
}

/// mantissa * 10^exponent, rounded correctly for every number that this program can use.
static double scale(u64 mantissa, int exponent) {
    static const double powers[] = {1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15,
                                    1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22};
    double x = (double)mantissa;
    if (mantissa == 0 || exponent < -400) return 0;
    if (exponent > 400) return __builtin_inf();
    for (; exponent > 22; exponent -= 22) x *= 1e22;
    for (; exponent < -22; exponent += 22) x /= 1e22;
    return exponent >= 0 ? x * powers[exponent] : x / powers[-exponent];
}

/// A number, or NaN if the next value is something else, which is skipped.
static bool number(scanner *s, int depth, double *out) {
    skip_space(s);
    int c = peek(s);
    *out = __builtin_nan("");
    if (c != '-' && !(c >= '0' && c <= '9')) return skip_value(s, depth);
    bool is_negative = c == '-';
    s->at += is_negative;
    // Up to 19 digits as a whole number, and a power of ten.
    u64 mantissa = 0;
    int digits = 0, exponent = 0;
    const u8 *start = s->at;
    for (; s->at < s->end && is_digit(*s->at); s->at++) {
        if (digits < 19) {
            mantissa = mantissa * 10 + (*s->at - '0');
            digits += mantissa != 0;
        } else exponent++;
    }
    TRY(s->at != start);
    if (peek(s) == '.') {
        start = ++s->at;
        for (; s->at < s->end && is_digit(*s->at); s->at++) {
            if (digits < 19) {
                mantissa = mantissa * 10 + (*s->at - '0');
                digits += mantissa != 0;
                exponent--;
            }
        }
        TRY(s->at != start);
    }
    if (peek(s) == 'e' || peek(s) == 'E') {
        s->at++;
        int sign = peek(s), value = 0;
        if (sign == '+' || sign == '-') s->at++;
        start = s->at;
        for (; s->at < s->end && is_digit(*s->at); s->at++) if (value < 100000) value = value * 10 + (*s->at - '0');
        TRY(s->at != start);
        exponent += sign == '-' ? -value : value;
    }
    c = peek(s);
    TRY(c < 0 || c == ',' || c == '}' || c == ']' || is_space((u8)c));
    double value = scale(mantissa, exponent);
    *out = is_negative ? -value : value;
    return true;
}

static size_t encode(u32 c, u8 out[4]) {
    if (c < 0x80) { out[0] = (u8)c; return 1; }
    if (c < 0x800) { out[0] = 0xC0 | c >> 6; out[1] = 0x80 | (c & 0x3F); return 2; }
    if (c < 0x10000) { out[0] = 0xE0 | c >> 12; out[1] = 0x80 | (c >> 6 & 0x3F); out[2] = 0x80 | (c & 0x3F); return 3; }
    out[0] = 0xF0 | c >> 18; out[1] = 0x80 | (c >> 12 & 0x3F); out[2] = 0x80 | (c >> 6 & 0x3F); out[3] = 0x80 | (c & 0x3F);
    return 4;
}

static bool hex4(scanner *s, u32 *out) {
    TRY(s->end - s->at >= 4);
    *out = 0;
    for (int i = 0; i < 4; i++) {
        u8 c = *s->at++, low = c | 0x20;
        TRY(is_digit(c) || (low >= 'a' && low <= 'f'));
        *out = *out * 16 + (is_digit(c) ? c - '0' : low - 'a' + 10);
    }
    return true;
}

/// The character of a \uXXXX, whose "\u" was read. Joins surrogate pairs; a lone one becomes U+FFFD.
static bool unicode_escape(scanner *s, u32 *out) {
    u32 low;
    TRY(hex4(s, out));
    if (*out < 0xD800 || *out > 0xDFFF) return true;
    if (*out <= 0xDBFF && s->end - s->at >= 6 && s->at[0] == '\\' && s->at[1] == 'u') {
        const u8 *back = s->at;
        s->at += 2;
        TRY(hex4(s, &low));
        if (low >= 0xDC00 && low <= 0xDFFF) { *out = 0x10000 + ((*out - 0xD800) << 10) + (low - 0xDC00); return true; }
        s->at = back;
    }
    *out = 0xFFFD;
    return true;
}

/// Decode a string, cut between two characters if it doesn't fit. Anything else is skipped and counts as missing.
static bool string(scanner *s, int depth, size_t *size, bool *is_cut, u8 *to, size_t capacity) {
    *size = 0;
    *is_cut = false;
    skip_space(s);
    if (peek(s) != '"') return skip_value(s, depth);
    s->at++;
    size_t used = 0;
    bool is_full = false;
    for (;;) {
        TRY(s->at < s->end);
        u8 encoded[4], c = *s->at++;
        const u8 *piece = encoded;
        size_t length = 1;
        if (c == '"') { *size = used; *is_cut = is_full; return true; }
        if (c == '\\') {
            TRY(s->at < s->end);
            switch (c = *s->at++) {
                case '"': case '\\': case '/': encoded[0] = c; break;
                case 'b': encoded[0] = '\b'; break;
                case 'f': encoded[0] = '\f'; break;
                case 'n': encoded[0] = '\n'; break;
                case 'r': encoded[0] = '\r'; break;
                case 't': encoded[0] = '\t'; break;
                case 'u': { u32 character; TRY(unicode_escape(s, &character)); length = encode(character, encoded); break; }
                default: return false;
            }
        } else {
            // One whole UTF-8 sequence, or a stray byte, which the renderer replaces.
            size_t want = (c & 0xE0) == 0xC0 ? 2 : (c & 0xF0) == 0xE0 ? 3 : (c & 0xF8) == 0xF0 ? 4 : 1;
            piece = s->at - 1;
            while (length < want && s->at < s->end && (*s->at & 0xC0) == 0x80) { s->at++; length++; }
        }
        if (!is_full && length <= capacity - used) {
            for (size_t i = 0; i < length; i++) to[used + i] = piece[i];
            used += length;
        } else is_full = true;
    }
}
#define STRING(field) string(s, depth, &(field).size, &(field).is_cut, (field).at, sizeof (field).at)

static bool percentage(scanner *s, int depth, i64 *out) {
    double x;
    TRY(number(s, depth, &x));
    *out = !(x >= 0) || x > 1.7976931348623157e308 ? MISSING : x >= 100 ? 100 : (i64)(x + 0.5);
    return true;
}
static bool count(scanner *s, int depth, i64 *out) {
    double x;
    TRY(number(s, depth, &x));
    *out = !(x >= 0) || x > 1e15 ? MISSING : (i64)(x + 0.5);
    return true;
}
static bool epoch(scanner *s, int depth, i64 *out) {
    double x;
    TRY(number(s, depth, &x));
    *out = !(x > 0) || x > 1e12 ? MISSING : (i64)(x + 0.5);
    return true;
}

static bool on_window(void *context, scanner *s, slice key, int depth) {
    i64 *window = context;  // the percentage and the reset time
    if (equal(key, S("used_percentage"))) return percentage(s, depth, &window[0]);
    if (equal(key, S("resets_at"))) return epoch(s, depth, &window[1]);
    return skip_value(s, depth);
}
static bool window(scanner *s, int depth, i64 *out) {
    out[0] = out[1] = MISSING;  // the last one wins, also when it is null
    return object(s, depth, out, on_window);
}
static bool on_limits(void *context, scanner *s, slice key, int depth) {
    struct input *in = context;
    if (equal(key, S("five_hour"))) return window(s, depth, &in->five);
    if (equal(key, S("seven_day"))) return window(s, depth, &in->week);
    return skip_value(s, depth);
}
static bool on_context(void *context, scanner *s, slice key, int depth) {
    struct input *in = context;
    if (equal(key, S("used_percentage"))) return percentage(s, depth, &in->ctx);
    return skip_value(s, depth);
}
static bool on_model(void *context, scanner *s, slice key, int depth) {
    struct input *in = context;
    if (equal(key, S("display_name"))) return STRING(in->model_name);
    if (equal(key, S("id"))) return STRING(in->model_id);
    return skip_value(s, depth);
}
static bool on_effort(void *context, scanner *s, slice key, int depth) {
    struct input *in = context;
    return equal(key, S("level")) ? STRING(in->effort) : skip_value(s, depth);
}
static bool on_workspace(void *context, scanner *s, slice key, int depth) {
    struct input *in = context;
    return equal(key, S("current_dir")) ? STRING(in->workspace) : skip_value(s, depth);
}
static bool on_worktree(void *context, scanner *s, slice key, int depth) {
    struct input *in = context;
    return equal(key, S("branch")) ? STRING(in->branch) : skip_value(s, depth);
}
static bool on_cost(void *context, scanner *s, slice key, int depth) {
    struct input *in = context;
    if (equal(key, S("total_lines_added"))) return count(s, depth, &in->added);
    if (equal(key, S("total_lines_removed"))) return count(s, depth, &in->removed);
    if (equal(key, S("total_duration_ms"))) return count(s, depth, &in->duration);
    return skip_value(s, depth);
}
static bool on_root(void *context, scanner *s, slice key, int depth) {
    struct input *in = context;
    if (equal(key, S("cwd"))) return STRING(in->cwd);
    if (equal(key, S("version"))) return STRING(in->version);
    if (equal(key, S("model"))) { in->model_name.size = in->model_id.size = 0; return object(s, depth, in, on_model); }
    if (equal(key, S("effort"))) { in->effort.size = 0; return object(s, depth, in, on_effort); }
    if (equal(key, S("workspace"))) { in->workspace.size = 0; return object(s, depth, in, on_workspace); }
    if (equal(key, S("worktree"))) { in->branch.size = 0; return object(s, depth, in, on_worktree); }
    if (equal(key, S("cost"))) { in->added = in->removed = in->duration = MISSING; return object(s, depth, in, on_cost); }
    if (equal(key, S("context_window"))) { in->ctx = MISSING; return object(s, depth, in, on_context); }
    if (equal(key, S("rate_limits"))) {
        in->five = in->five_reset = in->week = in->week_reset = MISSING;
        return object(s, depth, in, on_limits);
    }
    return skip_value(s, depth);
}

static void scan(slice data, struct input *in) {
    in->ctx = in->five = in->five_reset = in->week = in->week_reset = in->added = in->removed = in->duration = MISSING;
    in->model_name.size = in->model_id.size = in->effort.size = in->version.size = 0;
    in->cwd.size = in->workspace.size = in->branch.size = 0;
    in->cwd.is_cut = in->workspace.is_cut = false;
    scanner s = {data.at, data.at + data.size};
    if (starts(data, S("\xEF\xBB\xBF"))) s.at += 3;
    skip_space(&s);
    in->malformed = true;
    if (peek(&s) != '{' || !object(&s, 0, in, on_root)) return;
    skip_space(&s);
    in->malformed = s.at != s.end;
}

static bool is_empty(const struct input *in) {
    return (in->ctx & in->five & in->five_reset & in->week & in->week_reset & in->added & in->removed & in->duration) == MISSING &&
           (in->model_name.size | in->model_id.size | in->effort.size | in->version.size | in->cwd.size | in->workspace.size | in->branch.size) == 0;
}

// ---- the renderer (src/render.zig) ----

enum style { DIM, GREEN, YELLOW, RED, BOLD, BLUE, CYAN };
#define ESC "\x1b["
static const slice styles[3][7] = {
    {S(ESC "2m"), S(ESC "32m"), S(ESC "33m"), S(ESC "31m"), S(ESC "1m"), S(ESC "34m"), S(ESC "36m")},
    {S(ESC "38;5;245m"), S(ESC "38;5;78m"), S(ESC "38;5;179m"), S(ESC "38;5;203m"), S(ESC "1m"), S(ESC "38;5;75m"), S(ESC "38;5;80m")},
    {S(ESC "38;2;128;128;128m"), S(ESC "38;2;87;199;133m"), S(ESC "38;2;229;192;123m"), S(ESC "38;2;240;113;120m"), S(ESC "1m"),
     S(ESC "38;2;97;175;239m"), S(ESC "38;2;86;182;194m")},
};

/// The line being made, and all that it is made from.
struct line {
    const struct input *in;
    const struct options *options;
    const struct around *around;
    slice branch, gap, ellipsis;
    const slice *style;  // NULL without colours
    u8 *at;
    size_t size;
    bool is_full, is_first;
    int level;  // how many of the 16 steps of shortening apply; see src/render.zig
};
typedef struct line line;

static inline __attribute__((always_inline)) void put(line *l, slice s) {
    if (s.size > MOST_OUTPUT - 16 - l->size) { l->is_full = true; return; }
    memcpy(l->at + l->size, s.at, s.size);
    l->size += s.size;
}
static void put_number(line *l, u64 value) {
    u8 digits[20];
    size_t i = sizeof digits;
    do { digits[--i] = (u8)('0' + value % 10); value /= 10; } while (value);
    put(l, (slice){digits + i, sizeof digits - i});
}
static void on(line *l, enum style style) { if (l->style) put(l, l->style[style]); }
static void off(line *l) { if (l->style) put(l, S(ESC "0m")); }
static void styled(line *l, enum style style, slice text) { on(l, style); put(l, text); off(l); }
static void separate(line *l) { if (!l->is_first) put(l, l->gap); l->is_first = false; }
static bool has(const line *l, enum segment segment) { return l->options->segments >> segment & 1; }

/// The next character. A wrong or cut sequence gives U+FFFD and takes one byte.
static u32 decode(const u8 **at, const u8 *end) {
    const u8 *s = (*at)++;
    u32 c = s[0], least;
    int more;
    if (c < 0x80) return c;
    if ((c & 0xE0) == 0xC0) { more = 1; c &= 0x1F; least = 0x80; }
    else if ((c & 0xF0) == 0xE0) { more = 2; c &= 0x0F; least = 0x800; }
    else if ((c & 0xF8) == 0xF0) { more = 3; c &= 0x07; least = 0x10000; }
    else return 0xFFFD;
    if (end - s <= more) return 0xFFFD;
    for (int i = 1; i <= more; i++) {
        if ((s[i] & 0xC0) != 0x80) return 0xFFFD;
        c = c << 6 | (s[i] & 0x3F);
    }
    if (c < least || c > 0x10FFFF || (c >= 0xD800 && c <= 0xDFFF)) return 0xFFFD;
    *at += more;
    return c;
}

/// Control characters, and format characters that change text without being seen. Never printed.
static bool is_unsafe(u32 c) {
    return c < 0x20 || (c >= 0x7F && c <= 0x9F) || (c >= 0x200B && c <= 0x200F) || (c >= 0x202A && c <= 0x202E) ||
           (c >= 0x2060 && c <= 0x206F) || c == 0xFEFF || c == 0x061C || c == 0x2028 || c == 0x2029 || (c >= 0xFFF9 && c <= 0xFFFB) ||
           (c >= 0xE0000 && c <= 0xE007F) || c == 0x00AD || c == 0x034F || c == 0x180E || c == 0x115F || c == 0x1160 || c == 0x3164 || c == 0xFFA0;
}
static size_t columns_of(u32 c) {
    static const u16 wide[][2] = {
        {0x231A, 0x231B}, {0x23E9, 0x23EC}, {0x23F0, 0x23F0}, {0x23F3, 0x23F3}, {0x25FD, 0x25FE}, {0x2614, 0x2615}, {0x2648, 0x2653},
        {0x267F, 0x267F}, {0x2693, 0x2693}, {0x26A1, 0x26A1}, {0x26AA, 0x26AB}, {0x26BD, 0x26BE}, {0x26C4, 0x26C5}, {0x26CE, 0x26CE},
        {0x26D4, 0x26D4}, {0x26EA, 0x26EA}, {0x26F2, 0x26F3}, {0x26F5, 0x26F5}, {0x26FA, 0x26FA}, {0x26FD, 0x26FD}, {0x2705, 0x2705},
        {0x270A, 0x270B}, {0x2728, 0x2728}, {0x274C, 0x274C}, {0x274E, 0x274E}, {0x2753, 0x2755}, {0x2757, 0x2757}, {0x2795, 0x2797},
        {0x27B0, 0x27B0}, {0x27BF, 0x27BF}, {0x2B1B, 0x2B1C}, {0x2B50, 0x2B50}, {0x2B55, 0x2B55}};
    if ((c >= 0x0300 && c <= 0x036F) || (c >= 0xFE00 && c <= 0xFE0F) || (c >= 0x1AB0 && c <= 0x1AFF) || (c >= 0x20D0 && c <= 0x20FF)) return 0;
    if ((c >= 0x1100 && c <= 0x115F) || (c >= 0x2E80 && c <= 0xA4CF) || (c >= 0xAC00 && c <= 0xD7A3) || (c >= 0xF900 && c <= 0xFAFF) ||
        (c >= 0xFE30 && c <= 0xFE4F) || (c >= 0xFF00 && c <= 0xFF60) || (c >= 0xFFE0 && c <= 0xFFE6) || (c >= 0x1F300 && c <= 0x1FAFF) ||
        (c >= 0x20000 && c <= 0x3FFFD)) return 2;
    if (c >= 0x231A && c <= 0x2B55)
        for (size_t i = 0; i < sizeof wide / sizeof *wide; i++) if (c >= wide[i][0] && c <= wide[i][1]) return 2;
    return 1;
}

static size_t text_width(slice s) {
    size_t width = 0;
    for (const u8 *at = s.at, *end = at + s.size; at < end;) {
        u32 c = decode(&at, end);
        if (!is_unsafe(c)) width += columns_of(c);
    }
    return width;
}

/// Text from outside: safe characters only, at most `most` columns, with an ellipsis if it was cut.
static void put_text(line *l, slice s, size_t most) {
    size_t ellipsis = l->options->ascii ? 2 : 1, used = 0;
    bool fits = text_width(s) <= most;
    if (!fits) most = most > ellipsis ? most - ellipsis : 0;
    for (const u8 *at = s.at, *end = at + s.size; at < end;) {
        u32 c = decode(&at, end);
        if (is_unsafe(c)) continue;
        size_t width = columns_of(c);
        if (used + width > most) break;
        u8 encoded[4];
        put(l, (slice){encoded, encode(c, encoded)});
        used += width;
    }
    if (!fits) put(l, l->ellipsis);
}

static const u8 *skip_escape(const u8 *at, const u8 *end) {
    if (++at < end && *at == '[') {
        at++;
        while (at < end && !(*at >= 0x40 && *at <= 0x7E)) at++;
        if (at < end) at++;
    }
    return at;
}
/// How much of our own output fits in `most` columns, and how many columns that is. Colours take none.
static size_t cut(slice s, size_t most, size_t *width) {
    const u8 *at = s.at, *end = at + s.size;
    *width = 0;
    while (at < end) {
        if (*at == 0x1B) { at = skip_escape(at, end); continue; }
        const u8 *next = at;
        size_t columns = columns_of(decode(&next, end));
        if (*width + columns > most) break;
        *width += columns;
        at = next;
    }
    return (size_t)(at - s.at);
}
static size_t display_width(slice s) { size_t width; cut(s, SIZE_MAX, &width); return width; }

static enum style percentage_style(i64 p) { return p < 50 ? GREEN : p < 80 ? YELLOW : RED; }

static void put_bar(line *l, i64 percentage, size_t cells) {
    static const char partial[][4] = {"\u258F", "\u258E", "\u258D", "\u258C", "\u258B", "\u258A", "\u2589"};
    bool ascii = l->options->ascii;
    size_t p = percentage < 0 ? 0 : (size_t)percentage, eighths = (p * cells * 8 + 50) / 100;
    size_t full = ascii ? (eighths + 4) / 8 : eighths / 8, part = ascii ? 0 : eighths % 8;
    if (full > cells) full = cells;
    if (full || part) {
        on(l, percentage_style((i64)p));
        for (size_t i = 0; i < full; i++) put(l, ascii ? S("#") : S("\u2588"));
        if (part) put(l, (slice){(const u8 *)partial[part - 1], 3});
        off(l);
    }
    size_t drawn = full + (part > 0);
    if (drawn < cells) {
        on(l, DIM);
        for (; drawn < cells; drawn++) put(l, ascii ? S("-") : S("\u2591"));
        off(l);
    }
}

static void put_duration(line *l, u64 seconds) {
    if (seconds < 60) put(l, S("<1m"));
    else if (seconds < 3600) { put_number(l, seconds / 60); put(l, S("m")); }
    else if (seconds < 86400) { put_number(l, seconds / 3600); put(l, S("h")); put_number(l, seconds % 3600 / 60); put(l, S("m")); }
    else { put_number(l, seconds / 86400); put(l, S("d")); put_number(l, seconds % 86400 / 3600); put(l, S("h")); }
}

static void put_gauge(line *l, slice label, i64 percentage) {
    size_t cells = l->level >= 14 ? 0 : l->level >= 8 && l->options->bar > 4 ? 4 : l->options->bar;
    separate(l);
    if (l->level < 16) { styled(l, DIM, label); put(l, S(" ")); }
    if (cells) { put_bar(l, percentage, cells); put(l, S(" ")); }
    if (percentage < 0) { styled(l, DIM, l->options->ascii ? S("-") : S("\u2013")); return; }
    on(l, percentage_style(percentage));
    put_number(l, (u64)percentage);
    put(l, S("%"));
    off(l);
}

static void segment_usage(line *l, enum segment segment, slice label, i64 percentage, i64 reset, i64 window) {
    if (!has(l, segment) || percentage < 0) return;
    put_gauge(l, label, percentage);
    i64 left = reset - l->around->now;
    if (reset < 0 || left <= 0 || left > window + 60) return;
    if (l->level < 9) {
        // How far ahead of an even use of the window: "▲+14%", or "▼-15%" with room to spare.
        i64 elapsed = ((window - (left > window ? window : left)) * 100 + window / 2) / window, pace = percentage - elapsed;
        bool ascii = l->options->ascii;
        put(l, S(" "));
        on(l, pace >= 20 ? RED : pace >= 5 ? YELLOW : pace < 0 ? GREEN : DIM);
        if (pace >= 0) put(l, ascii ? S("^+") : S("\u25B2+"));
        else put(l, ascii ? S("v-") : S("\u25BC-"));
        put_number(l, (u64)(pace < 0 ? -pace : pace));
        put(l, S("%"));
        off(l);
    }
    if (l->level < 10) { put(l, S(" ")); on(l, DIM); put_duration(l, (u64)left); off(l); }
}

static void segment_model(line *l) {
    const struct input *in = l->in;
    slice name = in->model_name.size ? SLICE(in->model_name) : SLICE(in->model_id), effort = SLICE(in->effort);
    if (!has(l, MODEL) || l->level >= 13 || text_width(name) == 0) return;
    separate(l);
    on(l, BOLD); put_text(l, name, 32); off(l);
    if (has(l, EFFORT) && l->level < 4 && text_width(effort) > 0) { put(l, S(" ")); on(l, DIM); put_text(l, effort, 8); off(l); }
}

static slice trim_slashes(slice path) {
    while (path.size > 1 && path.at[path.size - 1] == '/') path.size--;
    return path;
}
/// Where the last `n` parts of a path start; 0 if it has fewer.
static size_t last_parts(slice path, int n) {
    for (size_t i = path.size; i > 0; i--) if (path.at[i - 1] == '/' && --n == 0) return i;
    return 0;
}

static void segment_profile(line *l) {
    if (!has(l, PROFILE) || l->level >= 6) return;
    slice folder = trim_slashes(l->around->config), name = from(folder, last_parts(folder, 1));
    if (equal(name, S(".claude"))) return;
    if (name.size > 8 && starts(name, S(".claude-"))) name = from(name, 8);
    if (text_width(name) == 0) return;
    separate(l);
    on(l, DIM); put(l, S("[")); put_text(l, name, 24); put(l, S("]")); off(l);
}

static void segment_cwd(line *l) {
    if (!has(l, CWD) || l->level >= 11) return;
    slice path = trim_slashes(l->in->cwd.size ? SLICE(l->in->cwd) : SLICE(l->in->workspace));
    if (text_width(path) == 0) return;
    slice home = trim_slashes(l->around->home);
    bool in_home = home.size && starts(path, home) && (path.size == home.size || path.at[home.size] == '/');
    separate(l);
    on(l, BLUE);
    if (l->level >= 5) {
        slice last = from(path, last_parts(path, 1));
        if (in_home && home.size == path.size) put(l, S("~"));
        else put_text(l, text_width(last) ? last : path, 40);  // the root has no last part
    } else {
        slice rest = in_home ? from(path, home.size) : path;
        size_t start = last_parts(path, 2);
        if (in_home + text_width(rest) <= 40) { if (in_home) put(l, S("~")); put_text(l, rest, 40); }
        else if (start) { put(l, l->ellipsis); put_text(l, from(path, start - 1), 64); }
        else put_text(l, path, 40);
    }
    off(l);
}

static void segment_branch_and_lines(line *l) {
    const struct input *in = l->in;
    bool is_shown = has(l, BRANCH) && (in->cwd.size || in->workspace.size) && l->level < 12 && text_width(l->branch) > 0;
    if (is_shown) { separate(l); on(l, CYAN); put_text(l, l->branch, l->level >= 7 ? 16 : 48); off(l); }
    i64 removed = in->removed < 0 ? 0 : in->removed;
    if (l->level >= 3 || !has(l, LINES) || in->added < 0 || (in->added | removed) == 0) return;
    if (is_shown) put(l, S(" ")); else separate(l);
    on(l, GREEN); put(l, S("+")); put_number(l, (u64)in->added); off(l);
    put(l, S(" "));
    on(l, RED); put(l, S("-")); put_number(l, (u64)removed); off(l);
}

static void segment_elapsed(line *l) {
    if (!has(l, ELAPSED) || l->level >= 2 || l->in->duration < 0) return;
    separate(l);
    on(l, DIM); put_duration(l, (u64)l->in->duration / 1000); off(l);
}
static void segment_version(line *l) {
    slice version = SLICE(l->in->version);
    if (!has(l, VERSION) || l->level >= 1 || text_width(version) == 0) return;
    separate(l);
    on(l, DIM); put(l, S("v")); put_text(l, version, 16); off(l);
}

enum part { ALL, USAGE, INFO };
static void build(line *l, enum part part) {
    const struct input *in = l->in;
    l->is_first = true;
    if (part != INFO) {
        if (has(l, CTX)) put_gauge(l, S("ctx"), in->ctx);
        segment_usage(l, FIVE, S("5h"), in->five, in->five_reset, 18000);
        segment_usage(l, WEEK, S("7d"), in->week, in->week_reset, 604800);
    }
    if (part != USAGE) {
        segment_model(l); segment_profile(l); segment_cwd(l); segment_branch_and_lines(l); segment_elapsed(l); segment_version(l);
    }
}

static bool colour_is_open(slice s) {
    for (size_t i = s.size; i-- > 1;) if (s.at[i - 1] == 0x1B && s.at[i] == '[') return !starts(from(s, i - 1), S(ESC "0m"));
    return false;
}

/// One line, at the first step of shortening that fits. The markers are never cut: their width is set aside.
static void fit(line *l, enum part part, size_t most, bool with_markers) {
    size_t start = l->size, room = 0;
    bool json = with_markers && l->in->malformed, flag = with_markers && l->options->is_bad, fits = false;
#define MADE ((slice){l->at + start, l->size - start})
    for (l->level = 0; l->level <= 16 && !fits; l->level++) {
        l->size = start;
        l->is_full = false;
        l->gap = l->level >= 15 ? S(" ") : S("  ");
        size_t reserved = (json + flag) * (l->gap.size + 5);
        room = most > reserved ? most - reserved : 0;
        build(l, part);
        fits = !l->is_full && display_width(MADE) <= room;
    }
    if (!fits) {
        size_t ignored;
        l->size = start + cut(MADE, room, &ignored);
        l->is_full = false;
        if (colour_is_open(MADE)) off(l);
    }
    if (json || flag) {
        l->is_first = display_width(MADE) == 0;
        if (json) { separate(l); styled(l, RED, S("!json")); }
        if (flag) { separate(l); styled(l, RED, S("!flag")); }
    }
    if (with_markers && display_width(MADE) > most) {
        // Both markers at the least width there is: they stand alone.
        l->size = start;
        if (json) styled(l, RED, S("!json"));
        if (json && flag && most >= 11) put(l, S(" "));
        if (flag) styled(l, RED, S("!flag"));
    }
#undef MADE
    l->gap = S("  ");
}

static size_t render(const struct input *in, const struct options *options, const struct around *around, u8 *to) {
    enum colour colour = around->no_colour ? NO_COLOUR : options->colour == AUTOMATIC ? SIXTEEN : (enum colour)options->colour;
    line l = {.in = in, .options = options, .around = around, .branch = in->branch.size ? SLICE(in->branch) : around->branch,
              .gap = S("  "), .ellipsis = options->ascii ? S("..") : S("\u2026"),
              .style = colour == NO_COLOUR ? NULL : styles[colour - SIXTEEN], .at = to};
    size_t reserve = 4 + 2 * (size_t)options->padding, most = around->columns > reserve + 10 ? around->columns - reserve : 10;
    if (in->malformed && is_empty(in)) {
        size_t markers = options->is_bad ? 11 : 5;
        if (most >= 11 + markers) { styled(&l, DIM, S("ggccstatus")); put(&l, S(" ")); }
        styled(&l, RED, S("!json"));
        if (options->is_bad) { if (most >= markers) put(&l, S(" ")); styled(&l, RED, S("!flag")); }
    } else if (options->lines >= 2) {
        fit(&l, USAGE, most, false);
        size_t first_end = l.size;
        put(&l, S("\n"));
        size_t second = l.size;
        fit(&l, INFO, most, true);
        if (l.size == second) l.size = first_end;
        else if (first_end == 0) { memmove(to, to + second, l.size - second); l.size -= second; }
    } else fit(&l, ALL, most, true);
    if (l.size == 0) put(&l, S("ggccstatus"));
    to[l.size++] = '\n';
    return l.size;
}

// ---- the branch, from .git and HEAD, without running git (src/git.zig and the reader in src/os.zig) ----

enum { NOT_FOUND = -1, IS_FOLDER = -2, REFUSED = -3 };

/// Read a small regular file of our own, all in one read. Returns its size or one of the above.
static long read_file(slice path, u8 *to, size_t capacity) {
    char name[MOST_PATH + 1];
    struct file_status status;
    if (path.size > MOST_PATH || memchr(path.at, 0, path.size)) return REFUSED;
    memcpy(name, path.at, path.size);
    name[path.size] = 0;
    long error = sys_status(HERE, name, NO_AUTOMOUNT, 0x1 | 0x8, &status);
    if (error == NO_ENTRY || error == NOT_A_DIRECTORY) return NOT_FOUND;
    u32 user = sys_user();
    if (error || status.uid != user) return REFUSED;
    if ((status.mode & KIND) == FOLDER) return IS_FOLDER;
    if ((status.mode & KIND) != REGULAR) return REFUSED;
    long fd = sys_open(name), size = REFUSED;
    if (fd < 0) return REFUSED;
    // Look again, at what was opened: it may have been swapped.
    if (sys_status((int)fd, "", EMPTY_PATH, 0x1 | 0x8 | 0x200, &status) == 0 && status.uid == user && (status.mode & KIND) == REGULAR) {
        do size = sys_read((int)fd, to, capacity); while (size == INTERRUPTED);
        if (size < 0 || ((size_t)size < capacity && (u64)size != status.size)) size = REFUSED;
    }
    sys_close((int)fd);
    return size;
}

static slice trim(slice s) {
    while (s.size && is_space(*s.at)) s = from(s, 1);
    while (s.size && is_space(s.at[s.size - 1])) s.size--;
    return s;
}

/// Join a folder and a name in `to`, which has room for MOST_PATH bytes.
static bool join(slice folder, slice name, u8 *to, slice *out) {
    size_t slash = !(folder.size && folder.at[folder.size - 1] == '/');
    TRY(folder.size + slash + name.size <= MOST_PATH);
    memcpy(to, folder.at, folder.size);
    if (slash) to[folder.size] = '/';
    memcpy(to + folder.size + slash, name.at, name.size);
    *out = (slice){to, folder.size + slash + name.size};
    return true;
}

static slice read_head(slice folder, u8 out[128]) {
    u8 path[MOST_PATH], content[513];
    slice name, none = {out, 0};
    if (!join(folder, S("HEAD"), path, &name)) return none;
    long size = read_file(name, content, sizeof content);
    if (size < 0 || size > 512) return none;
    slice text = trim((slice){content, (size_t)size});
    if (starts(text, S("ref:"))) {
        name = trim(from(text, 4));
        if (starts(name, S("refs/heads/"))) name = from(name, 11);
        if (equal(name, S(".invalid"))) return none;  // reftable: the branch is not in this file
        for (size_t i = 0; i < name.size; i++) if (is_space(name.at[i])) return none;
        if (name.size > 128) name.size = 128;
    } else {
        if (text.size != 40 && text.size != 64) return none;
        for (size_t i = 0; i < text.size; i++) {
            u8 low = text.at[i] | 0x20;
            if (!is_digit(text.at[i]) && !(low >= 'a' && low <= 'f')) return none;
        }
        name = first_of(text, 7);
    }
    memcpy(out, name.at, name.size);
    return (slice){out, name.size};
}

static bool is_ceiling(slice ceilings, slice folder) {
    while (ceilings.size) {
        const u8 *colon = memchr(ceilings.at, ':', ceilings.size);
        slice entry = first_of(ceilings, colon ? (size_t)(colon - ceilings.at) : ceilings.size);
        if (entry.size && entry.at[0] == '/' && equal(trim_slashes(entry), folder)) return true;
        if (!colon) break;
        ceilings = from(ceilings, entry.size + 1);
    }
    return false;
}

static slice find_branch(slice cwd, slice git_dir, slice ceilings, u8 out[128]) {
    u8 path[MOST_PATH], other[MOST_PATH], content[1025];
    slice name, none = {out, 0};
    if (!cwd.size || cwd.at[0] != '/') return none;
    slice folder = trim_slashes(cwd);
    if (git_dir.size) {
        if (git_dir.at[0] == '/') return read_head(git_dir, out);
        return join(folder, git_dir, path, &name) ? read_head(name, out) : none;
    }
    for (int step = 0; step < 32; step++) {
        if (!join(folder, S(".git"), path, &name)) return none;
        long size = read_file(name, content, sizeof content);
        if (size == IS_FOLDER) return read_head(name, out);
        if (size >= 0) {
            // A worktree or a submodule: a file that names the real folder.
            slice text = trim((slice){content, (size_t)size});
            if (size > 1024 || !starts(text, S("gitdir:"))) return none;
            slice target = trim(from(text, 7));
            if (!target.size) return none;
            if (target.at[0] == '/') return read_head(target, out);
            return join(folder, target, other, &name) ? read_head(name, out) : none;
        }
        if (size != NOT_FOUND || folder.size <= 1) return none;
        size_t slash = last_parts(folder, 1);
        folder = slash <= 1 ? first_of(folder, 1) : trim_slashes(first_of(folder, slash - 1));
        if (is_ceiling(ceilings, folder)) return none;
    }
    return none;
}

// ---- flags (src/flags.zig) ----

static const char help[] =
    "ggccstatus (C experiment) - status line for Claude Code. Reads the statusline JSON on stdin.\n\n"
#define LINE(text) text
#include "help.inc"
    ;

static i64 whole_number(slice s, size_t most_digits) {
    i64 value = 0;
    if (!s.size || s.size > most_digits) return MISSING;
    for (size_t i = 0; i < s.size; i++) {
        if (!is_digit(s.at[i])) return MISSING;
        value = value * 10 + (s.at[i] - '0');
    }
    return value;
}

static int find(slice s, const slice *names, int count) {
    for (int i = 0; i < count; i++) if (equal(s, names[i])) return i;
    return -1;
}

static bool parse_segments(slice value, u32 *out) {
    static const slice names[] = {S("ctx"), S("5h"), S("7d"), S("model"), S("effort"), S("profile"), S("cwd"), S("branch"), S("lines"), S("elapsed"), S("version")};
    u32 mask = 0;
    for (;;) {
        const u8 *plus = value.size ? memchr(value.at, '+', value.size) : NULL;
        int i = find(first_of(value, plus ? (size_t)(plus - value.at) : value.size), names, 11);
        TRY(i >= 0);
        mask |= 1u << i;
        if (!plus) break;
        value = from(value, (size_t)(plus - value.at) + 1);
    }
    *out = mask;
    return true;
}

enum action { RENDER, SHOW_VERSION, SHOW_HELP };
static enum action apply(struct options *o, slice argument) {
    static const slice colours[] = {S("auto"), S("16"), S("256"), S("true"), S("none")};
    bool good = false;
    if (argument.size < 3 || argument.size > 128 || !starts(argument, S("--"))) { o->is_bad = true; return RENDER; }
    slice name = from(argument, 2), value;
    const u8 *equals = memchr(name.at, '=', name.size);
    if (!equals) {
        if (equal(name, S("version"))) return SHOW_VERSION;
        if (equal(name, S("help"))) return SHOW_HELP;
        if (equal(name, S("ascii"))) { o->ascii = true; good = true; }
        else if (equal(name, S("no-git"))) { o->no_git = true; good = true; }
    } else {
        value = from(name, (size_t)(equals - name.at) + 1);
        name.size = (size_t)(equals - name.at);
        i64 n = whole_number(value, 4);
        if (equal(name, S("lines"))) { if ((good = equal(value, S("1")) || equal(value, S("2")))) o->lines = (u8)n; }
        else if (equal(name, S("color"))) { int i = find(value, colours, 5); if ((good = i >= 0)) o->colour = (u8)i; }
        else if (equal(name, S("segments"))) good = parse_segments(value, &o->segments);
        else if (equal(name, S("bar"))) { if ((good = n == 0 || (n >= 4 && n <= 16))) o->bar = (u8)n; }
        else if (equal(name, S("padding"))) { if ((good = n >= 0 && n <= 8)) o->padding = (u8)n; }
    }
    if (!good) o->is_bad = true;
    return RENDER;
}

// ---- the program (src/main.zig) ----

static const struct options defaults = {.lines = 1, .colour = AUTOMATIC, .bar = 8, .segments = ALL_SEGMENTS};
static char **environment;

/// A variable; empty if it isn't set.
static slice variable(slice name) {
    for (char **entry = environment; *entry; entry++) {
        size_t i = 0;
        while (i < name.size && (*entry)[i] == (char)name.at[i]) i++;
        if (i == name.size && (*entry)[i] == '=') return (slice){(const u8 *)*entry + i + 1, strlen(*entry + i + 1)};
    }
    return S("");
}
/// One that is too long counts as unset, since a part of it is another folder.
static slice folder_variable(slice name) { slice value = variable(name); return value.size > MOST_PATH ? S("") : value; }

static void print(slice s) {
    while (s.size) {
        long n = sys_write(1, s.at, s.size);
        if (n == INTERRUPTED) continue;
        if (n <= 0) break;
        s = from(s, (size_t)n);
    }
}

/// The first 64 KiB of the input. The rest is read too, so that the writer never waits.
static size_t read_input(u8 *to) {
    u8 rest[4096];
    size_t size = 0;
    for (int waits = 0;;) {
        long n = size < MOST_INPUT ? sys_read(0, to + size, MOST_INPUT - size) : sys_read(0, rest, sizeof rest);
        if (n == INTERRUPTED) continue;
        if (n == TRY_AGAIN && waits < 1024) {
            // The parent may have made it non-blocking. That isn't the end of the input.
            struct poll_entry entry = {0, 1, 0};
            long ready = sys_poll(&entry);
            waits++;
            if (ready < 0 && ready != INTERRUPTED) break;
            continue;
        }
        if (n <= 0) break;
        waits = 0;
        if (size < MOST_INPUT) size += (size_t)n;
    }
    return size;
}

static u8 json[MOST_INPUT];
static struct input input;
static u8 output[MOST_OUTPUT];

size_t line_c(const u8 *data, size_t size, const struct options *options, const struct around *around, u8 *to) {
    static struct input in;
    scan((slice){data, size}, &in);
    return render(&in, options, around, to);
}

void program(int count, char **arguments, char **variables) {
    struct options options = defaults;
    environment = variables;
#ifdef BENCH  // the pure work, many times over, as zig-helpers/rattle_bench.zig does it
    struct around fixed = {.now = 1796341000, .columns = 200, .home = S("/home/user"), .branch = S("main")};
    i64 turns = count > 1 ? whole_number((slice){(const u8 *)arguments[1], strlen(arguments[1])}, 18) : 1;
    size_t length = read_input(json), size = 0;
    for (i64 i = 0; i < turns; i++) {
        __asm__ volatile("" : : "r"(json) : "memory");
        scan((slice){json, length}, &input);
        size = render(&input, &options, &fixed, output);
    }
    print((slice){output, size});
    sys_exit();
#endif
    for (int i = 1; i < count; i++) {
        if (i > 32) { options.is_bad = true; break; }
        switch (apply(&options, (slice){(const u8 *)arguments[i], strlen(arguments[i])})) {
            case RENDER: break;
            case SHOW_VERSION: print(S("ggccstatus 1.1.0-c-experiment\n")); sys_exit();
            case SHOW_HELP: print(S(help)); sys_exit();
        }
    }
    // By hand in a terminal, explain instead of waiting for input that never comes.
    if (sys_is_terminal(0)) { print(S(help)); sys_exit(); }
    scan((slice){json, read_input(json)}, &input);

    i64 columns = whole_number(variable(S("COLUMNS")), 18);
    u8 branch[128];
    struct around around = {.now = sys_time(), .columns = columns > 0 && columns < 100000 ? (u32)columns : 80, .no_colour = variable(S("NO_COLOR")).size > 0,
                            .home = folder_variable(S("HOME")), .config = folder_variable(S("CLAUDE_CONFIG_DIR")), .branch = S("")};
#ifdef HOOKS
    i64 now = whole_number(variable(S("GGCC_TEST_NOW")), 18);
    if (now >= 0) around.now = now;
#endif
    if (!input.branch.size && !options.no_git && options.segments >> BRANCH & 1) {
        slice cwd = input.cwd.size ? SLICE(input.cwd) : SLICE(input.workspace);
        bool is_cut = input.cwd.size ? input.cwd.is_cut : input.workspace.is_cut;
        // Without the whole of these we could look where the user ruled it out.
        slice git_dir = variable(S("GIT_DIR")), ceilings = variable(S("GIT_CEILING_DIRECTORIES"));
        if (!is_cut && git_dir.size <= MOST_PATH && ceilings.size <= MOST_PATH) around.branch = find_branch(cwd, git_dir, ceilings, branch);
    }
    print((slice){output, render(&input, &options, &around, output)});
    sys_exit();
}
