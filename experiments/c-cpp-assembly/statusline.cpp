// The ggccstatus status line in C++23: a port of src/*.zig, Linux only. An experiment.
// Only header-only parts of the standard library, no exceptions and no allocation, so that it also builds without one.
// Nothing here checks bounds at run time, as Zig's safe build does; see RESULT.md for the tests.
#include "system.h"

#include <algorithm>
#include <array>
#include <limits>
#include <optional>
#include <string_view>

namespace {

using std::optional, std::nullopt, std::string_view;
using namespace std::literals;

string_view view(slice s) { return {reinterpret_cast<const char *>(s.at), s.size}; }
// Not substr: that one throws, which would pull in the C++ library.
constexpr string_view from(string_view s, size_t start) { s.remove_prefix(start); return s; }
constexpr string_view first(string_view s, size_t size) { return {s.data(), std::min(size, s.size())}; }

constexpr bool is_space(int c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r'; }
constexpr bool is_digit(int c) { return c >= '0' && c <= '9'; }
constexpr bool within(char32_t c, char32_t low, char32_t high) { return c >= low && c <= high; }
template <typename... T> constexpr bool is_any(char32_t c, T... of) { return ((c == static_cast<char32_t>(of)) || ...); }

/// One character as UTF-8.
class Encoded {
public:
    constexpr explicit Encoded(char32_t c) {
        if (c < 0x80) add(c);
        else if (c < 0x800) add(0xC0 | c >> 6), rest(c, 1);
        else if (c < 0x10000) add(0xE0 | c >> 12), rest(c, 2);
        else add(0xF0 | c >> 18), rest(c, 3);
    }
    constexpr string_view get() const { return {bytes, size}; }

private:
    constexpr void add(char32_t byte) { bytes[size++] = static_cast<char>(byte); }
    constexpr void rest(char32_t c, int count) { while (count--) add(0x80 | (c >> 6 * count & 0x3F)); }
    char bytes[4];
    size_t size = 0;
};

// ---- the JSON scanner: one pass, no allocation (src/scan.zig) ----

template <size_t Capacity> class Text {
public:
    void clear() { size = 0; is_cut = false; }
    bool has() const { return size > 0; }
    string_view get() const { return {bytes, size}; }

    size_t size;
    bool is_cut;  // it was longer than there is room for
    char bytes[Capacity];
};

struct Window {
    optional<int> percentage;
    optional<i64> reset;
};

struct Input {
    /// Give all seven texts to `use`.
    auto texts(auto use) { return use(model_name, model_id, effort, version, cwd, workspace, branch); }

    optional<int> context;
    Window five, week;
    optional<i64> added, removed, duration;
    bool is_malformed;
    Text<48> model_name, model_id;
    Text<8> effort;
    Text<24> version;
    Text<1024> cwd, workspace;
    Text<128> branch;

    void clear() {
        context.reset();
        five = week = {};
        added = removed = duration = nullopt;
        texts([](auto &...text) { (text.clear(), ...); });
    }
    bool is_empty() {
        return !context && !five.percentage && !five.reset && !week.percentage && !week.reset && !added && !removed && !duration &&
               texts([](auto &...text) { return !(text.has() || ...); });
    }
};

constexpr double infinity = std::numeric_limits<double>::infinity();

/// mantissa * 10^exponent, rounded correctly for every number that this program can use.
double scale(u64 mantissa, int exponent) {
    static constexpr std::array powers{1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15,
                                       1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22};
    double x = static_cast<double>(mantissa);
    if (mantissa == 0 || exponent < -400) return 0;
    if (exponent > 400) return infinity;
    for (; exponent > 22; exponent -= 22) x *= 1e22;
    for (; exponent < -22; exponent += 22) x /= 1e22;
    return exponent >= 0 ? x * powers[exponent] : x / powers[-exponent];
}

/// Every function that reads gives false when the JSON is malformed, and then reading stops.
class Scanner {
public:
    explicit Scanner(string_view data) : at(data.data()), end(at + data.size()) {}

    bool document(Input &in) {
        if (string_view(at, end).starts_with("\xEF\xBB\xBF"sv)) at += 3;
        skip_space();
        if (peek() != '{' || !root(in)) return false;
        skip_space();
        return at == end;
    }

private:
    static constexpr int most_depth = 16;
    const char *at, *end;

    int peek() const { return at < end ? static_cast<unsigned char>(*at) : -1; }
    void skip_space() { while (at < end && is_space(*at)) ++at; }
    bool expect(char c) { return peek() == c ? ++at, true : false; }

    /// The raw bytes between the quotes. A key written with escapes never matches one of ours.
    optional<string_view> raw_string() {
        if (!expect('"')) return nullopt;
        for (const char *start = at; at < end; ++at) {
            if (*at == '"') return string_view(start, at++);
            if (*at == '\\' && ++at >= end) break;
        }
        return nullopt;
    }

    /// Skip any value. Brackets are only counted: lenient about what is inside, strict about depth and the end.
    bool skip_value(int depth) {
        skip_space();
        const int c = peek();
        if (c == '"') return raw_string().has_value();
        if (c == '{' || c == '[') {
            for (int nest = 0; at < end; ++at) {
                switch (*at) {
                    case '"': if (!raw_string()) return false; --at; break;
                    case '{': case '[': if (depth + ++nest > most_depth) return false; break;
                    case '}': case ']': if (--nest == 0) return ++at, true; break;
                }
            }
            return false;
        }
        const char *start = at;
        for (; at < end; ++at) {
            if (is_space(*at) || is_any(*at, ',', '}', ']')) break;
            if (is_any(*at, '"', '{', '[', ':')) return false;
        }
        return at != start;
    }

    /// Give every member of an object to `on(key, depth)`, which must consume the value. Anything else is skipped.
    bool object(int depth, auto on) {
        skip_space();
        if (peek() != '{') return skip_value(depth);
        if (depth >= most_depth) return false;
        ++at;
        skip_space();
        if (expect('}')) return true;
        for (;;) {
            skip_space();
            const auto key = raw_string();
            if (!key) return false;
            skip_space();
            if (!expect(':')) return false;
            skip_space();
            if (!on(*key, depth + 1)) return false;
            skip_space();
            if (expect('}')) return true;
            if (!expect(',')) return false;
        }
    }

    /// Digits, each given to `on`; false if there are none.
    bool digits(auto on) {
        const char *start = at;
        for (; at < end && is_digit(*at); ++at) on(*at - '0');
        return at != start;
    }

    /// A number, or NaN if the next value is something else, which is skipped.
    bool number(int depth, double &out) {
        skip_space();
        out = std::numeric_limits<double>::quiet_NaN();
        if (peek() != '-' && !is_digit(peek())) return skip_value(depth);
        const bool is_negative = expect('-');
        // Up to 19 digits as a whole number, and a power of ten.
        u64 mantissa = 0;
        int significant = 0, exponent = 0;
        const auto add = [&](int digit) {
            if (significant >= 19) return false;
            mantissa = mantissa * 10 + digit;
            significant += mantissa != 0;
            return true;
        };
        if (!digits([&](int digit) { exponent += !add(digit); })) return false;
        if (expect('.') && !digits([&](int digit) { exponent -= add(digit); })) return false;
        if (expect('e') || expect('E')) {
            const bool is_small = expect('-');
            if (!is_small) expect('+');
            int value = 0;
            if (!digits([&](int digit) { if (value < 100'000) value = value * 10 + digit; })) return false;
            exponent += is_small ? -value : value;
        }
        if (const int c = peek(); c >= 0 && !is_space(c) && !is_any(c, ',', '}', ']')) return false;
        out = scale(mantissa, exponent);
        if (is_negative) out = -out;
        return true;
    }

    /// A number as the nearest whole one, or nothing if it isn't one that `is_good` accepts.
    template <typename T> bool rounded(int depth, optional<T> &out, auto is_good, double most = infinity) {
        double x;
        if (!number(depth, x)) return false;
        out = is_good(x) ? optional(static_cast<T>(std::min(x, most) + 0.5)) : nullopt;
        return true;
    }
    bool percentage(int depth, optional<int> &out) { return rounded(depth, out, [](double x) { return x >= 0 && x < infinity; }, 100); }
    bool count(int depth, optional<i64> &out) { return rounded(depth, out, [](double x) { return x >= 0 && x <= 1e15; }); }
    bool epoch(int depth, optional<i64> &out) { return rounded(depth, out, [](double x) { return x > 0 && x <= 1e12; }); }

    optional<char32_t> hex4() {
        if (end - at < 4) return nullopt;
        char32_t value = 0;
        for (const char *stop = at + 4; at < stop; ++at) {
            const char low = *at | 0x20;
            if (is_digit(*at)) value = value * 16 + (*at - '0');
            else if (low >= 'a' && low <= 'f') value = value * 16 + (low - 'a' + 10);
            else return nullopt;
        }
        return value;
    }

    /// The character of a \uXXXX, whose "\u" was read. Joins surrogate pairs; a lone one becomes U+FFFD.
    optional<char32_t> unicode_escape() {
        const auto high = hex4();
        if (!high || !within(*high, 0xD800, 0xDFFF)) return high;
        if (*high <= 0xDBFF && end - at >= 6 && at[0] == '\\' && at[1] == 'u') {
            const char *back = at;
            at += 2;
            const auto low = hex4();
            if (!low) return nullopt;
            if (within(*low, 0xDC00, 0xDFFF)) return 0x10000 + ((*high - 0xD800) << 10) + (*low - 0xDC00);
            at = back;
        }
        return 0xFFFD;
    }

    /// Decode a string, cut between two characters if it doesn't fit. Anything else is skipped and counts as missing.
    template <size_t Capacity> bool string(int depth, Text<Capacity> &out) {
        out.clear();
        skip_space();
        if (peek() != '"') return skip_value(depth);
        ++at;
        size_t size = 0;
        bool is_full = false;
        const auto add = [&](string_view piece) {
            if (is_full || piece.size() > Capacity - size) { is_full = true; return; }
            for (const char c : piece) out.bytes[size++] = c;
        };
        while (at < end) {
            const char c = *at++;
            if (c == '"') {
                out.size = size;
                out.is_cut = is_full;
                return true;
            }
            if (c == '\\') {
                if (at >= end) return false;
                switch (const char escaped = *at++) {
                    case '"': case '\\': case '/': add({&escaped, 1}); break;
                    case 'b': add("\b"sv); break;
                    case 'f': add("\f"sv); break;
                    case 'n': add("\n"sv); break;
                    case 'r': add("\r"sv); break;
                    case 't': add("\t"sv); break;
                    case 'u': {
                        const auto character = unicode_escape();
                        if (!character) return false;
                        add(Encoded(*character).get());
                        break;
                    }
                    default: return false;
                }
            } else {
                // One whole UTF-8 sequence, or a stray byte, which the renderer replaces.
                const char *start = at - 1;
                const int want = (c & 0xE0) == 0xC0 ? 2 : (c & 0xF0) == 0xE0 ? 3 : (c & 0xF8) == 0xF0 ? 4 : 1;
                while (at < end && at - start < want && (*at & 0xC0) == 0x80) ++at;
                add({start, at});
            }
        }
        return false;
    }

    // What to read. The last of two equal keys wins, also when it is null, so every object clears its fields first.
    bool window(int depth, Window &out) {
        out = {};
        return object(depth, [&](string_view key, int inner) {
            if (key == "used_percentage"sv) return percentage(inner, out.percentage);
            if (key == "resets_at"sv) return epoch(inner, out.reset);
            return skip_value(inner);
        });
    }
    /// An object of which only one string matters.
    template <size_t Capacity> bool only(int depth, string_view name, Text<Capacity> &out) {
        out.clear();
        return object(depth, [&](string_view key, int inner) { return key == name ? string(inner, out) : skip_value(inner); });
    }
    bool root(Input &in) {
        return object(0, [&](string_view key, int depth) {
            if (key == "cwd"sv) return string(depth, in.cwd);
            if (key == "version"sv) return string(depth, in.version);
            if (key == "model"sv) {
                in.model_name.clear();
                in.model_id.clear();
                return object(depth, [&](string_view name, int inner) {
                    if (name == "display_name"sv) return string(inner, in.model_name);
                    if (name == "id"sv) return string(inner, in.model_id);
                    return skip_value(inner);
                });
            }
            if (key == "effort"sv) return only(depth, "level"sv, in.effort);
            if (key == "workspace"sv) return only(depth, "current_dir"sv, in.workspace);
            if (key == "worktree"sv) return only(depth, "branch"sv, in.branch);
            if (key == "cost"sv) {
                in.added = in.removed = in.duration = nullopt;
                return object(depth, [&](string_view name, int inner) {
                    if (name == "total_lines_added"sv) return count(inner, in.added);
                    if (name == "total_lines_removed"sv) return count(inner, in.removed);
                    if (name == "total_duration_ms"sv) return count(inner, in.duration);
                    return skip_value(inner);
                });
            }
            if (key == "context_window"sv) {
                in.context.reset();
                return object(depth, [&](string_view name, int inner) {
                    return name == "used_percentage"sv ? percentage(inner, in.context) : skip_value(inner);
                });
            }
            if (key == "rate_limits"sv) {
                in.five = in.week = {};
                return object(depth, [&](string_view name, int inner) {
                    if (name == "five_hour"sv) return window(inner, in.five);
                    if (name == "seven_day"sv) return window(inner, in.week);
                    return skip_value(inner);
                });
            }
            return skip_value(depth);
        });
    }
};

void scan(string_view data, Input &in) {
    in.clear();
    in.is_malformed = !Scanner(data).document(in);
}

// ---- text: characters, their safety and their width (src/render.zig) ----

/// The next character, taken off the front of `s`. A wrong or cut sequence gives U+FFFD and takes one byte.
char32_t decode(string_view &s) {
    const string_view all = s;
    char32_t c = static_cast<unsigned char>(all[0]), least;
    size_t more;
    s.remove_prefix(1);
    if (c < 0x80) return c;
    if ((c & 0xE0) == 0xC0) more = 1, c &= 0x1F, least = 0x80;
    else if ((c & 0xF0) == 0xE0) more = 2, c &= 0x0F, least = 0x800;
    else if ((c & 0xF8) == 0xF0) more = 3, c &= 0x07, least = 0x10000;
    else return 0xFFFD;
    if (all.size() <= more) return 0xFFFD;
    for (size_t i = 1; i <= more; i++) {
        if ((all[i] & 0xC0) != 0x80) return 0xFFFD;
        c = c << 6 | (all[i] & 0x3F);
    }
    if (c < least || c > 0x10FFFF || within(c, 0xD800, 0xDFFF)) return 0xFFFD;
    s.remove_prefix(more);
    return c;
}

/// Control characters, and format characters that change text without being seen. Never printed.
constexpr bool is_unsafe(char32_t c) {
    return c < 0x20 || within(c, 0x7F, 0x9F) || within(c, 0x200B, 0x200F) || within(c, 0x202A, 0x202E) || within(c, 0x2060, 0x206F) ||
           is_any(c, 0xFEFFu, 0x061Cu, 0x2028u, 0x2029u) || within(c, 0xFFF9, 0xFFFB) || within(c, 0xE0000, 0xE007F) ||
           is_any(c, 0x00ADu, 0x034Fu, 0x180Eu, 0x115Fu, 0x1160u, 0x3164u, 0xFFA0u);
}

struct Range { char16_t low, high; };
constexpr std::array wide_symbols = std::to_array<Range>({
    {0x231A, 0x231B}, {0x23E9, 0x23EC}, {0x23F0, 0x23F0}, {0x23F3, 0x23F3}, {0x25FD, 0x25FE}, {0x2614, 0x2615}, {0x2648, 0x2653},
    {0x267F, 0x267F}, {0x2693, 0x2693}, {0x26A1, 0x26A1}, {0x26AA, 0x26AB}, {0x26BD, 0x26BE}, {0x26C4, 0x26C5}, {0x26CE, 0x26CE},
    {0x26D4, 0x26D4}, {0x26EA, 0x26EA}, {0x26F2, 0x26F3}, {0x26F5, 0x26F5}, {0x26FA, 0x26FA}, {0x26FD, 0x26FD}, {0x2705, 0x2705},
    {0x270A, 0x270B}, {0x2728, 0x2728}, {0x274C, 0x274C}, {0x274E, 0x274E}, {0x2753, 0x2755}, {0x2757, 0x2757}, {0x2795, 0x2797},
    {0x27B0, 0x27B0}, {0x27BF, 0x27BF}, {0x2B1B, 0x2B1C}, {0x2B50, 0x2B50}, {0x2B55, 0x2B55}});

constexpr size_t columns_of(char32_t c) {
    if (within(c, 0x0300, 0x036F) || within(c, 0xFE00, 0xFE0F) || within(c, 0x1AB0, 0x1AFF) || within(c, 0x20D0, 0x20FF)) return 0;
    if (within(c, 0x1100, 0x115F) || within(c, 0x2E80, 0xA4CF) || within(c, 0xAC00, 0xD7A3) || within(c, 0xF900, 0xFAFF) || within(c, 0xFE30, 0xFE4F) ||
        within(c, 0xFF00, 0xFF60) || within(c, 0xFFE0, 0xFFE6) || within(c, 0x1F300, 0x1FAFF) || within(c, 0x20000, 0x3FFFD)) return 2;
    return within(c, 0x231A, 0x2B55) && std::ranges::any_of(wide_symbols, [=](Range r) { return within(c, r.low, r.high); }) ? 2 : 1;
}

size_t text_width(string_view s) {
    size_t width = 0;
    while (!s.empty()) if (const char32_t c = decode(s); !is_unsafe(c)) width += columns_of(c);
    return width;
}

/// How much of our own output fits in `most` columns, and how many columns that is. Colours take none.
struct Fit { size_t size, columns; };
Fit fit_columns(string_view s, size_t most) {
    size_t width = 0;
    string_view rest = s;
    while (!rest.empty()) {
        if (rest[0] == '\x1b') {
            rest.remove_prefix(1);
            if (rest.starts_with('[')) {
                rest.remove_prefix(1);
                while (!rest.empty() && !within(static_cast<unsigned char>(rest[0]), 0x40, 0x7E)) rest.remove_prefix(1);
                if (!rest.empty()) rest.remove_prefix(1);
            }
            continue;
        }
        string_view next = rest;
        const size_t columns = columns_of(decode(next));
        if (width + columns > most) break;
        width += columns;
        rest = next;
    }
    return {s.size() - rest.size(), width};
}
size_t display_width(string_view s) { return fit_columns(s, SIZE_MAX).columns; }

// ---- paths ----

string_view trim_slashes(string_view path) {
    while (path.size() > 1 && path.ends_with('/')) path.remove_suffix(1);
    return path;
}
/// Where the last `n` parts of a path start; 0 if it has fewer.
size_t last_parts(string_view path, int n) {
    for (size_t i = path.size(); i > 0; i--) if (path[i - 1] == '/' && --n == 0) return i;
    return 0;
}

// ---- the renderer (src/render.zig) ----

enum Style { Dim, Green, Yellow, Red, Bold, Blue, Cyan };
enum class Part { All, Usage, Info };
using Styles = std::array<string_view, 7>;
constexpr std::array<Styles, 3> all_styles{{
    {"\x1b[2m"sv, "\x1b[32m"sv, "\x1b[33m"sv, "\x1b[31m"sv, "\x1b[1m"sv, "\x1b[34m"sv, "\x1b[36m"sv},
    {"\x1b[38;5;245m"sv, "\x1b[38;5;78m"sv, "\x1b[38;5;179m"sv, "\x1b[38;5;203m"sv, "\x1b[1m"sv, "\x1b[38;5;75m"sv, "\x1b[38;5;80m"sv},
    {"\x1b[38;2;128;128;128m"sv, "\x1b[38;2;87;199;133m"sv, "\x1b[38;2;229;192;123m"sv, "\x1b[38;2;240;113;120m"sv, "\x1b[1m"sv,
     "\x1b[38;2;97;175;239m"sv, "\x1b[38;2;86;182;194m"sv},
}};
constexpr string_view reset = "\x1b[0m"sv;

class Renderer {
public:
    Renderer(Input &in, const options &options, const around &around, char *to)
        : in(in), opt(options), now(around.now), columns(around.columns), home(trim_slashes(view(around.home))),
          config(trim_slashes(view(around.config))), branch(in.branch.has() ? in.branch.get() : view(around.branch)),
          ellipsis(options.ascii ? ".."sv : "…"sv), ascii(options.ascii),
          styles(around.no_colour || options.colour == NO_COLOUR ? nullptr : &all_styles[options.colour == AUTOMATIC ? 0 : options.colour - SIXTEEN]), out(to) {}

    size_t render() {
        const size_t reserve = 4 + 2 * size_t{opt.padding}, most = columns > reserve + 10 ? columns - reserve : 10;
        if (in.is_malformed && in.is_empty()) {
            const size_t markers = opt.is_bad ? 11 : 5;
            if (most >= 11 + markers) styled(Dim, "ggccstatus"sv), put(" "sv);
            styled(Red, "!json"sv);
            if (opt.is_bad) {
                if (most >= markers) put(" "sv);
                styled(Red, "!flag"sv);
            }
        } else if (opt.lines >= 2) {
            fit(Part::Usage, most, false);
            const size_t first_end = size;
            put("\n"sv);
            const size_t second = size;
            fit(Part::Info, most, true);
            if (size == second) size = first_end;
            else if (first_end == 0) std::copy(out + second, out + size, out), size -= second;
        } else fit(Part::All, most, true);
        if (size == 0) put("ggccstatus"sv);
        out[size++] = '\n';
        return size;
    }

private:
    Input &in;
    const options &opt;
    const i64 now;
    const size_t columns;
    const string_view home, config, branch, ellipsis;
    const bool ascii;
    const Styles *const styles;  // null without colours
    char *const out;
    size_t size = 0;
    string_view gap = "  "sv;
    bool is_full = false, is_first = true;
    int level = 0;  // how many of the 16 steps of shortening apply; see src/render.zig

    void put(string_view s) {
        if (s.size() > MOST_OUTPUT - 16 - size) { is_full = true; return; }
        __builtin_memcpy(out + size, s.data(), s.size());
        size += s.size();
    }
    void put(u64 value) {
        std::array<char, 20> digits;
        size_t i = digits.size();
        do digits[--i] = static_cast<char>('0' + value % 10); while (value /= 10);
        put({&digits[i], digits.size() - i});
    }
    /// Whatever `draw` puts, in a colour.
    void coloured(Style style, auto draw) {
        if (styles) put((*styles)[style]);
        draw();
        if (styles) put(reset);
    }
    void styled(Style style, string_view text) { coloured(style, [&] { put(text); }); }
    void separate() { if (!is_first) put(gap); is_first = false; }
    bool has(segment segment) const { return opt.segments >> segment & 1; }

    /// Text from outside: safe characters only, at most `most` columns, with an ellipsis if it was cut.
    void put_text(string_view s, size_t most) {
        const size_t ellipsis_width = ascii ? 2 : 1;
        const bool fits = text_width(s) <= most;
        if (!fits) most = most > ellipsis_width ? most - ellipsis_width : 0;
        for (size_t used = 0; !s.empty();) {
            const char32_t c = decode(s);
            if (is_unsafe(c)) continue;
            used += columns_of(c);
            if (used > most) break;
            put(Encoded(c).get());
        }
        if (!fits) put(ellipsis);
    }

    static Style percentage_style(int p) { return p < 50 ? Green : p < 80 ? Yellow : Red; }

    void put_bar(int percentage, size_t cells) {
        static constexpr std::array partial{"▏"sv, "▎"sv, "▍"sv, "▌"sv, "▋"sv, "▊"sv, "▉"sv};
        const size_t eighths = (percentage * cells * 8 + 50) / 100, part = ascii ? 0 : eighths % 8;
        const size_t full = std::min(ascii ? (eighths + 4) / 8 : eighths / 8, cells), drawn = full + (part > 0);
        if (drawn) coloured(percentage_style(percentage), [&] {
            for (size_t i = 0; i < full; i++) put(ascii ? "#"sv : "█"sv);
            if (part) put(partial[part - 1]);
        });
        if (drawn < cells) coloured(Dim, [&] { for (size_t i = drawn; i < cells; i++) put(ascii ? "-"sv : "░"sv); });
    }

    void put_duration(u64 seconds) {
        const auto two = [&](u64 large, string_view unit, u64 small, string_view smaller) { put(large), put(unit), put(small), put(smaller); };
        if (seconds < 60) put("<1m"sv);
        else if (seconds < 3600) put(seconds / 60), put("m"sv);
        else if (seconds < 86'400) two(seconds / 3600, "h"sv, seconds % 3600 / 60, "m"sv);
        else two(seconds / 86'400, "d"sv, seconds % 86'400 / 3600, "h"sv);
    }

    void put_gauge(string_view label, optional<int> percentage) {
        const size_t cells = level >= 14 ? 0 : level >= 8 ? std::min<size_t>(opt.bar, 4) : opt.bar;
        separate();
        if (level < 16) styled(Dim, label), put(" "sv);
        if (cells) put_bar(percentage.value_or(0), cells), put(" "sv);
        if (percentage) coloured(percentage_style(*percentage), [&] { put(static_cast<u64>(*percentage)), put("%"sv); });
        else styled(Dim, ascii ? "-"sv : "–"sv);
    }

    void usage(segment segment, string_view label, const Window &use, i64 window) {
        if (!has(segment) || !use.percentage) return;
        put_gauge(label, use.percentage);
        if (!use.reset) return;
        const i64 left = *use.reset - now;
        if (left <= 0 || left > window + 60) return;
        if (level < 9) {
            // How far ahead of an even use of the window: "▲+14%", or "▼-15%" with room to spare.
            const i64 elapsed = ((window - std::min(left, window)) * 100 + window / 2) / window, pace = *use.percentage - elapsed;
            put(" "sv);
            coloured(pace >= 20 ? Red : pace >= 5 ? Yellow : pace < 0 ? Green : Dim, [&] {
                put(pace >= 0 ? (ascii ? "^+"sv : "▲+"sv) : ascii ? "v-"sv : "▼-"sv);
                put(static_cast<u64>(pace < 0 ? -pace : pace));
                put("%"sv);
            });
        }
        if (level < 10) put(" "sv), coloured(Dim, [&] { put_duration(static_cast<u64>(left)); });
    }

    void model() {
        const string_view name = in.model_name.has() ? in.model_name.get() : in.model_id.get(), effort = in.effort.get();
        if (!has(MODEL) || level >= 13 || text_width(name) == 0) return;
        separate();
        coloured(Bold, [&] { put_text(name, 32); });
        if (has(EFFORT) && level < 4 && text_width(effort) > 0) put(" "sv), coloured(Dim, [&] { put_text(effort, 8); });
    }

    void profile() {
        if (!has(PROFILE) || level >= 6) return;
        string_view name = from(config, last_parts(config, 1));
        if (name == ".claude"sv) return;
        if (name.size() > 8 && name.starts_with(".claude-"sv)) name.remove_prefix(8);
        if (text_width(name) == 0) return;
        separate();
        coloured(Dim, [&] { put("["sv), put_text(name, 24), put("]"sv); });
    }

    void cwd() {
        if (!has(CWD) || level >= 11) return;
        const string_view path = trim_slashes(in.cwd.has() ? in.cwd.get() : in.workspace.get());
        if (text_width(path) == 0) return;
        const bool in_home = !home.empty() && path.starts_with(home) && (path.size() == home.size() || path[home.size()] == '/');
        separate();
        coloured(Blue, [&] {
            if (level >= 5) {
                const string_view last = from(path, last_parts(path, 1));
                if (in_home && home.size() == path.size()) put("~"sv);
                else put_text(text_width(last) ? last : path, 40);  // the root has no last part
                return;
            }
            const string_view rest = in_home ? from(path, home.size()) : path;
            if (in_home + text_width(rest) <= 40) {
                if (in_home) put("~"sv);
                put_text(rest, 40);
            } else if (const size_t start = last_parts(path, 2)) put(ellipsis), put_text(from(path, start - 1), 64);
            else put_text(path, 40);
        });
    }

    void branch_and_lines() {
        const bool is_shown = has(BRANCH) && (in.cwd.has() || in.workspace.has()) && level < 12 && text_width(branch) > 0;
        if (is_shown) separate(), coloured(Cyan, [&] { put_text(branch, level >= 7 ? 16 : 48); });
        const i64 removed = in.removed.value_or(0);
        if (level >= 3 || !has(LINES) || !in.added || (*in.added == 0 && removed == 0)) return;
        if (is_shown) put(" "sv); else separate();
        coloured(Green, [&] { put("+"sv), put(static_cast<u64>(*in.added)); });
        put(" "sv);
        coloured(Red, [&] { put("-"sv), put(static_cast<u64>(removed)); });
    }

    void elapsed() {
        if (!has(ELAPSED) || level >= 2 || !in.duration) return;
        separate();
        coloured(Dim, [&] { put_duration(static_cast<u64>(*in.duration) / 1000); });
    }

    void version() {
        if (!has(VERSION) || level >= 1 || text_width(in.version.get()) == 0) return;
        separate();
        coloured(Dim, [&] { put("v"sv), put_text(in.version.get(), 16); });
    }

    void build(Part part) {
        is_first = true;
        if (part != Part::Info) {
            if (has(CTX)) put_gauge("ctx"sv, in.context);
            usage(FIVE, "5h"sv, in.five, 18'000);
            usage(WEEK, "7d"sv, in.week, 604'800);
        }
        if (part != Part::Usage) model(), profile(), cwd(), branch_and_lines(), elapsed(), version();
    }

    /// One line, at the first step of shortening that fits. The markers are never cut: their width is set aside.
    void fit(Part part, size_t most, bool with_markers) {
        const size_t start = size;
        const bool json = with_markers && in.is_malformed, flag = with_markers && opt.is_bad;
        const auto made = [&] { return string_view(out + start, size - start); };
        size_t room = 0;
        bool fits = false;
        for (level = 0; level <= 16 && !fits; level++) {
            size = start;
            is_full = false;
            gap = level >= 15 ? " "sv : "  "sv;
            const size_t reserved = (json + flag) * (gap.size() + 5);
            room = most > reserved ? most - reserved : 0;
            build(part);
            fits = !is_full && display_width(made()) <= room;
        }
        if (!fits) {
            size = start + fit_columns(made(), room).size;
            is_full = false;
            // Close a colour that the cut left open.
            if (const size_t last = made().rfind("\x1b["sv); last != string_view::npos && !from(made(), last).starts_with(reset) && styles) put(reset);
        }
        if (json || flag) {
            is_first = display_width(made()) == 0;
            if (json) separate(), styled(Red, "!json"sv);
            if (flag) separate(), styled(Red, "!flag"sv);
        }
        if (with_markers && display_width(made()) > most) {
            // Both markers at the least width there is: they stand alone.
            size = start;
            if (json) styled(Red, "!json"sv);
            if (json && flag && most >= 11) put(" "sv);
            if (flag) styled(Red, "!flag"sv);
        }
        gap = "  "sv;
    }
};

// ---- the branch, from .git and HEAD, without running git (src/git.zig and the reader in src/os.zig) ----

class File {
public:
    explicit File(const char *name) : fd(static_cast<int>(sys_open(name))) {}
    ~File() { if (fd >= 0) sys_close(fd); }
    File(const File &) = delete;
    File &operator=(const File &) = delete;
    const int fd;
};

enum class Kind { NotFound, Folder, Refused, Read };
template <size_t Capacity> struct Content {
    Kind kind = Kind::Refused;
    size_t size = 0;
    char bytes[Capacity + 1];  // one more than allowed, so that a longer file is seen and refused
    string_view get() const { return {bytes, size}; }

    /// Read a small regular file of our own, all in one read.
    explicit Content(string_view path) {
        char name[MOST_PATH + 1];
        file_status status;
        if (path.size() > MOST_PATH || path.contains('\0')) return;
        *std::ranges::copy(path, name).out = 0;
        const long error = sys_status(HERE, name, NO_AUTOMOUNT, 0x1 | 0x8, &status);
        if (error == NO_ENTRY || error == NOT_A_DIRECTORY) kind = Kind::NotFound;
        const u32 user = sys_user();
        if (error || status.uid != user) return;
        if ((status.mode & KIND) == FOLDER) kind = Kind::Folder;
        if ((status.mode & KIND) != REGULAR) return;
        // Look again, at what was opened: it may have been swapped.
        const File file(name);
        if (file.fd < 0 || sys_status(file.fd, "", EMPTY_PATH, 0x1 | 0x8 | 0x200, &status) || status.uid != user || (status.mode & KIND) != REGULAR) return;
        long got;
        do got = sys_read(file.fd, bytes, sizeof bytes); while (got == INTERRUPTED);
        if (got < 0 || got > static_cast<long>(Capacity) || static_cast<u64>(got) != status.size) return;
        size = static_cast<size_t>(got);
        kind = Kind::Read;
    }
};

string_view trim(string_view s) {
    while (!s.empty() && is_space(s.front())) s.remove_prefix(1);
    while (!s.empty() && is_space(s.back())) s.remove_suffix(1);
    return s;
}

/// A folder and a name, joined. Too long is no path at all.
class Path {
public:
    Path(string_view folder, string_view name) {
        const bool slash = !folder.ends_with('/');
        if (folder.size() + slash + name.size() > MOST_PATH) return;
        char *end = std::ranges::copy(folder, bytes).out;
        if (slash) *end++ = '/';
        size = static_cast<size_t>(std::ranges::copy(name, end).out - bytes);
    }
    explicit operator bool() const { return size > 0; }
    string_view get() const { return {bytes, size}; }

private:
    size_t size = 0;
    char bytes[MOST_PATH];
};

using Branch = Text<128>;

void read_head(string_view folder, Branch &out) {
    const Path path(folder, "HEAD"sv);
    if (!path) return;
    const Content<512> head(path.get());
    if (head.kind != Kind::Read) return;
    string_view name = trim(head.get());
    if (name.starts_with("ref:"sv)) {
        name = trim(from(name, 4));
        if (name.starts_with("refs/heads/"sv)) name.remove_prefix(11);
        if (name == ".invalid"sv || std::ranges::any_of(name, is_space)) return;  // reftable: the branch is not in this file
    } else {
        const auto is_hex = [](char c) { return is_digit(c) || within(c | 0x20, 'a', 'f'); };
        if ((name.size() != 40 && name.size() != 64) || !std::ranges::all_of(name, is_hex)) return;
        name = first(name, 7);
    }
    name = first(name, sizeof out.bytes);
    std::ranges::copy(name, out.bytes);
    out.size = name.size();
}

bool is_ceiling(string_view ceilings, string_view folder) {
    while (!ceilings.empty()) {
        const string_view entry = first(ceilings, ceilings.find(':'));
        if (entry.starts_with('/') && trim_slashes(entry) == folder) return true;
        ceilings.remove_prefix(std::min(entry.size() + 1, ceilings.size()));
    }
    return false;
}

void find_branch(string_view cwd, string_view git_dir, string_view ceilings, Branch &out) {
    /// Another folder may be named from the one that names it.
    const auto read_from = [&](string_view folder, string_view target) {
        if (target.starts_with('/')) return read_head(target, out);
        if (const Path path(folder, target); path) read_head(path.get(), out);
    };
    if (!cwd.starts_with('/')) return;
    string_view folder = trim_slashes(cwd);
    if (!git_dir.empty()) return read_from(folder, git_dir);
    for (int step = 0; step < 32; step++) {
        const Path path(folder, ".git"sv);
        if (!path) return;
        const Content<1024> content(path.get());
        if (content.kind == Kind::Folder) return read_head(path.get(), out);
        if (content.kind == Kind::Read) {
            // A worktree or a submodule: a file that names the real folder.
            const string_view text = trim(content.get());
            if (!text.starts_with("gitdir:"sv)) return;
            const string_view target = trim(from(text, 7));
            return target.empty() ? void() : read_from(folder, target);
        }
        if (content.kind == Kind::Refused || folder.size() <= 1) return;
        const size_t slash = last_parts(folder, 1);
        folder = slash <= 1 ? first(folder, 1) : trim_slashes(first(folder, slash - 1));
        if (is_ceiling(ceilings, folder)) return;
    }
}

// ---- flags (src/flags.zig) ----

constexpr string_view help =
    "ggccstatus (C++ experiment) - status line for Claude Code. Reads the statusline JSON on stdin.\n\n"
#define LINE(text) text
#include "help.inc"
    ""sv;

optional<i64> whole_number(string_view s, size_t most_digits) {
    if (s.empty() || s.size() > most_digits || !std::ranges::all_of(s, is_digit)) return nullopt;
    i64 value = 0;
    for (const char c : s) value = value * 10 + (c - '0');
    return value;
}

template <size_t Size> optional<int> find(string_view s, const std::array<string_view, Size> &names) {
    const auto at = std::ranges::find(names, s);
    return at == names.end() ? nullopt : optional(static_cast<int>(at - names.begin()));
}

optional<u32> parse_segments(string_view value) {
    static constexpr std::array names{"ctx"sv, "5h"sv, "7d"sv, "model"sv, "effort"sv, "profile"sv, "cwd"sv, "branch"sv, "lines"sv, "elapsed"sv, "version"sv};
    for (u32 mask = 0;;) {
        const string_view name = first(value, value.find('+'));
        const auto i = find(name, names);
        if (!i) return nullopt;
        mask |= 1u << *i;
        if (name.size() == value.size()) return mask;
        value.remove_prefix(name.size() + 1);
    }
}

enum class Action { Render, Version, Help };

/// Set a field if there is a value for it.
bool set(u8 &field, optional<i64> value) { if (value) field = static_cast<u8>(*value); return value.has_value(); }

Action apply(options &o, string_view argument) {
    static constexpr std::array colours{"auto"sv, "16"sv, "256"sv, "true"sv, "none"sv};
    const auto is_good = [&](string_view name, string_view value) {
        const auto n = whole_number(value, 4);
        const auto number = [&](auto accept) { return n && accept(*n) ? n : nullopt; };
        if (name == "lines"sv) return set(o.lines, value.size() == 1 ? number([](i64 i) { return i == 1 || i == 2; }) : nullopt);
        if (name == "color"sv) return set(o.colour, find(value, colours));
        if (name == "bar"sv) return set(o.bar, number([](i64 i) { return i == 0 || (i >= 4 && i <= 16); }));
        if (name == "padding"sv) return set(o.padding, number([](i64 i) { return i <= 8; }));
        if (name != "segments"sv) return false;
        const auto mask = parse_segments(value);
        if (mask) o.segments = *mask;
        return mask.has_value();
    };
    if (argument.size() >= 3 && argument.size() <= 128 && argument.starts_with("--"sv)) {
        const string_view body = from(argument, 2), name = first(body, body.find('='));
        if (name.size() < body.size()) {
            if (is_good(name, from(body, name.size() + 1))) return Action::Render;
        } else {
            if (name == "version"sv) return Action::Version;
            if (name == "help"sv) return Action::Help;
            if (name == "ascii"sv) return o.ascii = true, Action::Render;
            if (name == "no-git"sv) return o.no_git = true, Action::Render;
        }
    }
    o.is_bad = true;
    return Action::Render;
}

// ---- the program (src/main.zig) ----

constexpr options defaults{.lines = 1, .colour = AUTOMATIC, .bar = 8, .padding = 0, .ascii = 0, .no_git = 0, .is_bad = 0, .unused = 0, .segments = ALL_SEGMENTS};

class Environment {
public:
    explicit Environment(char **variables) : variables(variables) {}
    /// A variable; empty if it isn't set.
    string_view operator[](string_view name) const {
        for (char **entry = variables; *entry; entry++)
            if (string_view line(*entry); line.size() > name.size() && line[name.size()] == '=' && line.starts_with(name)) return from(line, name.size() + 1);
        return {};
    }
    /// One that is too long counts as unset, since a part of it is another folder.
    slice folder(string_view name) const {
        const string_view value = (*this)[name];
        return {reinterpret_cast<const u8 *>(value.data()), value.size() > MOST_PATH ? 0 : value.size()};
    }

private:
    char **variables;
};

void print(string_view s) {
    while (!s.empty()) {
        const long n = sys_write(1, s.data(), s.size());
        if (n == INTERRUPTED) continue;
        if (n <= 0) break;
        s.remove_prefix(static_cast<size_t>(n));
    }
}

/// The first 64 KiB of the input. The rest is read too, so that the writer never waits.
template <size_t Capacity> string_view read_input(std::array<char, Capacity> &to) {
    std::array<char, 4096> rest;
    size_t size = 0;
    for (int waits = 0;;) {
        const long n = size < Capacity ? sys_read(0, to.data() + size, Capacity - size) : sys_read(0, rest.data(), rest.size());
        if (n == INTERRUPTED) continue;
        if (n == TRY_AGAIN && waits < 1024) {
            // The parent may have made it non-blocking. That isn't the end of the input.
            poll_entry entry{0, 1, 0};
            const long ready = sys_poll(&entry);
            waits++;
            if (ready < 0 && ready != INTERRUPTED) break;
            continue;
        }
        if (n <= 0) break;
        waits = 0;
        if (size < Capacity) size += static_cast<size_t>(n);
    }
    return {to.data(), size};
}

constinit std::array<char, MOST_INPUT> json{};
constinit std::array<char, MOST_OUTPUT> output{};
constinit Input input{};

}  // namespace

extern "C" size_t line_cpp(const u8 *data, size_t size, const options *options, const around *around, u8 *to) {
    scan({reinterpret_cast<const char *>(data), size}, input);
    return Renderer(input, *options, *around, reinterpret_cast<char *>(to)).render();
}

extern "C" void program(int count, char **arguments, char **variables) {
    options options = defaults;
#ifdef BENCH  // the pure work, many times over, as zig-helpers/rattle_bench.zig does it
    const auto bytes = [](string_view s) { return slice{reinterpret_cast<const u8 *>(s.data()), s.size()}; };
    const around fixed{.now = 1796341000, .columns = 200, .no_colour = 0, .home = bytes("/home/user"sv), .config = {}, .branch = bytes("main"sv)};
    const string_view data = read_input(json);
    size_t size = 0;
    for (i64 turns = count > 1 ? whole_number(arguments[1], 18).value_or(1) : 1; turns > 0; turns--) {
        __asm__ volatile("" : : "r"(json.data()) : "memory");
        scan(data, input);
        size = Renderer(input, options, fixed, output.data()).render();
    }
    print({output.data(), size});
    sys_exit();
#endif
    for (int i = 1; i < count; i++) {
        if (i > 32) { options.is_bad = true; break; }
        switch (apply(options, arguments[i])) {
            case Action::Render: break;
            case Action::Version: print("ggccstatus 1.1.0-cpp-experiment\n"sv); sys_exit();
            case Action::Help: print(help); sys_exit();
        }
    }
    // By hand in a terminal, explain instead of waiting for input that never comes.
    if (sys_is_terminal(0)) { print(help); sys_exit(); }
    scan(read_input(json), input);

    const Environment environment(variables);
    const i64 columns = whole_number(environment["COLUMNS"sv], 18).value_or(0);
    around around{.now = sys_time(), .columns = columns > 0 && columns < 100'000 ? static_cast<u32>(columns) : 80, .no_colour = !environment["NO_COLOR"sv].empty(),
                  .home = environment.folder("HOME"sv), .config = environment.folder("CLAUDE_CONFIG_DIR"sv), .branch = {}};
#ifdef HOOKS
    around.now = whole_number(environment["GGCC_TEST_NOW"sv], 18).value_or(around.now);
#endif
    if (!input.branch.has() && !options.no_git && options.segments >> BRANCH & 1) {
        const Text<1024> &cwd = input.cwd.has() ? input.cwd : input.workspace;
        // Without the whole of these we could look where the user ruled it out.
        const string_view git_dir = environment["GIT_DIR"sv], ceilings = environment["GIT_CEILING_DIRECTORIES"sv];
        if (!cwd.is_cut && git_dir.size() <= MOST_PATH && ceilings.size() <= MOST_PATH) find_branch(cwd.get(), git_dir, ceilings, input.branch);
    }
    print({output.data(), Renderer(input, options, around, output.data()).render()});
    sys_exit();
}
