//! Finds the current git branch by reading `.git` and `HEAD` directly (PLAN.md 6.5).
//! No subprocess. File access goes through a small interface so the logic is testable
//! and the real implementation can refuse anything that is not a small regular file.
const std = @import("std");

pub const ReadResult = union(enum) {
    /// Nothing exists at this path.
    not_found,
    /// The path is a directory.
    is_dir,
    /// Something exists but it is not a regular file we can read (device, pipe, error).
    other,
    /// Number of bytes read into the caller's buffer.
    ok: usize,
};

/// Directories examined on the way up: the working directory and up to 31 of its parents.
pub const max_walk = 32;
pub const max_path = 1024;
const gitfile_cap = 1024;
const head_cap = 512;

pub const Config = struct {
    cwd: []const u8,
    /// Value of GIT_DIR, or empty.
    git_dir: []const u8 = "",
    /// Value of GIT_CEILING_DIRECTORIES, or empty.
    ceilings: []const u8 = "",
    windows: bool,
};

fn isSep(cfg: Config, b: u8) bool {
    return b == '/' or (cfg.windows and b == '\\');
}

/// UNC and device paths are never opened: they can reach the network or block.
fn isForbidden(cfg: Config, p: []const u8) bool {
    if (!cfg.windows) return false;
    return p.len >= 2 and isSep(cfg, p[0]) and isSep(cfg, p[1]);
}

fn isAbsolute(cfg: Config, p: []const u8) bool {
    if (cfg.windows) {
        return p.len >= 3 and std.ascii.isAlphabetic(p[0]) and p[1] == ':' and isSep(cfg, p[2]);
    }
    return p.len >= 1 and p[0] == '/';
}

/// Length of the filesystem root at the start of an absolute path ("/" or "C:\").
fn rootLen(cfg: Config) usize {
    return if (cfg.windows) 3 else 1;
}

fn trimSeps(cfg: Config, p: []const u8) []const u8 {
    var end = p.len;
    const min = rootLen(cfg);
    while (end > min and isSep(cfg, p[end - 1])) end -= 1;
    return p[0..end];
}

/// Parent directory, or null at the filesystem root.
fn parent(cfg: Config, p: []const u8) ?[]const u8 {
    const min = rootLen(cfg);
    if (p.len <= min) return null;
    var i = p.len;
    while (i > min and !isSep(cfg, p[i - 1])) i -= 1;
    if (i <= min) return p[0..min];
    return trimSeps(cfg, p[0 .. i - 1]);
}

fn pathEql(cfg: Config, a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (x == y) continue;
        if (cfg.windows and ((isSep(cfg, x) and isSep(cfg, y)) or std.ascii.toLower(x) == std.ascii.toLower(y))) continue;
        return false;
    }
    return true;
}

fn isCeiling(cfg: Config, dir: []const u8) bool {
    const delim: u8 = if (cfg.windows) ';' else ':';
    var it = std.mem.splitScalar(u8, cfg.ceilings, delim);
    while (it.next()) |entry| {
        if (entry.len == 0 or !isAbsolute(cfg, entry)) continue;
        if (pathEql(cfg, trimSeps(cfg, entry), dir)) return true;
    }
    return false;
}

const PathBuf = struct {
    buf: [max_path]u8 = undefined,
    len: usize = 0,

    fn set(self: *PathBuf, parts: []const []const u8) bool {
        var n: usize = 0;
        for (parts) |part| {
            if (part.len > self.buf.len - n) return false;
            @memcpy(self.buf[n..][0..part.len], part);
            n += part.len;
        }
        self.len = n;
        return true;
    }

    fn slice(self: *const PathBuf) []const u8 {
        return self.buf[0..self.len];
    }
};

fn join(cfg: Config, out: *PathBuf, dir: []const u8, name: []const u8) bool {
    const sep: []const u8 = if (cfg.windows) "\\" else "/";
    if (dir.len > 0 and isSep(cfg, dir[dir.len - 1])) return out.set(&.{ dir, name });
    return out.set(&.{ dir, sep, name });
}

fn trimWs(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

/// Branch name from the contents of a HEAD file, or empty if there is nothing to show.
pub fn parseHead(content: []const u8, out: []u8) []const u8 {
    const text = trimWs(content);
    const ref_prefix = "ref:";
    if (std.mem.startsWith(u8, text, ref_prefix)) {
        const ref = trimWs(text[ref_prefix.len..]);
        const heads = "refs/heads/";
        const name = if (std.mem.startsWith(u8, ref, heads)) ref[heads.len..] else ref;
        // Reftable repositories keep a placeholder here; the real branch is not in this file.
        if (name.len == 0 or std.mem.eql(u8, name, ".invalid")) return out[0..0];
        if (std.mem.indexOfAny(u8, name, " \t\r\n") != null) return out[0..0];
        const n = @min(name.len, out.len);
        @memcpy(out[0..n], name[0..n]);
        return out[0..n];
    }
    if (text.len == 40 or text.len == 64) {
        for (text) |ch| if (!std.ascii.isHex(ch)) return out[0..0];
        const n = @min(7, out.len);
        @memcpy(out[0..n], text[0..n]);
        return out[0..n];
    }
    return out[0..0];
}

fn readHead(fs: anytype, cfg: Config, git_dir: []const u8, out: []u8) []const u8 {
    if (isForbidden(cfg, git_dir)) return out[0..0];
    var path: PathBuf = .{};
    if (!join(cfg, &path, git_dir, "HEAD")) return out[0..0];
    // One byte more than the limit, so a longer file is recognised and refused, not cut.
    var buf: [head_cap + 1]u8 = undefined;
    return switch (fs.read(path.slice(), &buf)) {
        .ok => |n| if (n > head_cap) out[0..0] else parseHead(buf[0..n], out),
        else => out[0..0],
    };
}

/// The branch for `cfg.cwd`, written into `out`; empty if there is none or anything looks unusual.
/// `fs` must provide `read(path, buf) ReadResult`, which only ever reads small regular files.
pub fn findBranch(fs: anytype, cfg: Config, out: []u8) []const u8 {
    const none = out[0..0];
    if (!isAbsolute(cfg, cfg.cwd) or isForbidden(cfg, cfg.cwd)) return none;
    const start = trimSeps(cfg, cfg.cwd);

    if (cfg.git_dir.len > 0) {
        if (isAbsolute(cfg, cfg.git_dir)) return readHead(fs, cfg, cfg.git_dir, out);
        if (isForbidden(cfg, cfg.git_dir)) return none;
        var abs: PathBuf = .{};
        if (!join(cfg, &abs, start, cfg.git_dir)) return none;
        return readHead(fs, cfg, abs.slice(), out);
    }

    var dir = start;
    var steps: usize = 0;
    while (steps < max_walk) : (steps += 1) {
        var dot_git: PathBuf = .{};
        if (!join(cfg, &dot_git, dir, ".git")) return none;
        var buf: [gitfile_cap + 1]u8 = undefined;
        switch (fs.read(dot_git.slice(), &buf)) {
            .is_dir => return readHead(fs, cfg, dot_git.slice(), out),
            .ok => |n| {
                if (n > gitfile_cap) return none;
                // A worktree or submodule: ".git" is a file naming the real git directory.
                const text = trimWs(buf[0..n]);
                const key = "gitdir:";
                if (!std.mem.startsWith(u8, text, key)) return none;
                const target = trimWs(text[key.len..]);
                if (target.len == 0 or isForbidden(cfg, target)) return none;
                if (isAbsolute(cfg, target)) return readHead(fs, cfg, target, out);
                var abs: PathBuf = .{};
                if (!join(cfg, &abs, dir, target)) return none;
                return readHead(fs, cfg, abs.slice(), out);
            },
            .other => return none,
            .not_found => {},
        }
        const up = parent(cfg, dir) orelse return none;
        if (isCeiling(cfg, up)) return none;
        dir = up;
    }
    return none;
}

// ---------------------------------------------------------------------------------------------

const testing = std.testing;

const FakeFs = struct {
    const Entry = struct { path: []const u8, content: ?[]const u8 = null, other: bool = false };
    entries: []const Entry,
    reads: usize = 0,

    pub fn read(self: *FakeFs, path: []const u8, buf: []u8) ReadResult {
        self.reads += 1;
        for (self.entries) |e| {
            if (!std.mem.eql(u8, e.path, path)) continue;
            if (e.other) return .other;
            const c = e.content orelse return .is_dir;
            const n = @min(c.len, buf.len);
            @memcpy(buf[0..n], c[0..n]);
            return .{ .ok = n };
        }
        return .not_found;
    }
};

fn branchOf(entries: []const FakeFs.Entry, cfg: Config) ![]const u8 {
    const S = struct {
        var out: [128]u8 = undefined;
    };
    var fs = FakeFs{ .entries = entries };
    return findBranch(&fs, cfg, &S.out);
}

test "parseHead" {
    var out: [128]u8 = undefined;
    try testing.expectEqualStrings("main", parseHead("ref: refs/heads/main\n", &out));
    try testing.expectEqualStrings("feature/x-1", parseHead("ref: refs/heads/feature/x-1\r\n", &out));
    try testing.expectEqualStrings("refs/remotes/origin/main", parseHead("ref: refs/remotes/origin/main", &out));
    try testing.expectEqualStrings("0123abc", parseHead("0123abcdef0123abcdef0123abcdef0123abcdef\n", &out));
    try testing.expectEqualStrings("0123abc", parseHead("0123abcdef0123abcdef0123abcdef0123abcdef0123abcdef0123abcdef0123\n", &out));
    try testing.expectEqualStrings("", parseHead("ref: refs/heads/.invalid\n", &out));
    try testing.expectEqualStrings("", parseHead("", &out));
    try testing.expectEqualStrings("", parseHead("ref: ", &out));
    try testing.expectEqualStrings("", parseHead("0123abcdef0123abcdef0123abcdef0123abcdeg", &out));
    try testing.expectEqualStrings("", parseHead("0123abc", &out));
    try testing.expectEqualStrings("", parseHead("ref: refs/heads/a b", &out));
    try testing.expectEqualStrings("", parseHead("\x00\x00\x00\x00", &out));
}

test "plain repository, found from a subdirectory" {
    const fs = [_]FakeFs.Entry{
        .{ .path = "/home/u/proj/.git" },
        .{ .path = "/home/u/proj/.git/HEAD", .content = "ref: refs/heads/main\n" },
    };
    try testing.expectEqualStrings("main", try branchOf(&fs, .{ .cwd = "/home/u/proj", .windows = false }));
    try testing.expectEqualStrings("main", try branchOf(&fs, .{ .cwd = "/home/u/proj/src/deep/", .windows = false }));
    try testing.expectEqualStrings("", try branchOf(&fs, .{ .cwd = "/home/u/other", .windows = false }));
    try testing.expectEqualStrings("", try branchOf(&fs, .{ .cwd = "relative/path", .windows = false }));
    try testing.expectEqualStrings("", try branchOf(&fs, .{ .cwd = "", .windows = false }));
}

test "repository at the filesystem root" {
    const fs = [_]FakeFs.Entry{
        .{ .path = "/.git" },
        .{ .path = "/.git/HEAD", .content = "ref: refs/heads/rooted\n" },
    };
    try testing.expectEqualStrings("rooted", try branchOf(&fs, .{ .cwd = "/a/b", .windows = false }));
    try testing.expectEqualStrings("rooted", try branchOf(&fs, .{ .cwd = "/", .windows = false }));
}

test "windows worktree: .git file with absolute forward-slash gitdir" {
    const fs = [_]FakeFs.Entry{
        .{ .path = "C:\\Dev\\repo\\.claude\\worktrees\\wt-1\\.git", .content = "gitdir: C:/Dev/repo/.git/worktrees/wt-1\n" },
        .{ .path = "C:/Dev/repo/.git/worktrees/wt-1\\HEAD", .content = "ref: refs/heads/feature/invoice\n" },
    };
    try testing.expectEqualStrings("feature/invoice", try branchOf(&fs, .{ .cwd = "C:\\Dev\\repo\\.claude\\worktrees\\wt-1", .windows = true }));
    try testing.expectEqualStrings("feature/invoice", try branchOf(&fs, .{ .cwd = "C:\\Dev\\repo\\.claude\\worktrees\\wt-1\\src", .windows = true }));
}

test "submodule: relative gitdir is resolved against the .git file's directory" {
    const fs = [_]FakeFs.Entry{
        .{ .path = "/r/sub/.git", .content = "gitdir: ../.git/modules/sub\n" },
        .{ .path = "/r/sub/../.git/modules/sub/HEAD", .content = "0123abcdef0123abcdef0123abcdef0123abcdef\n" },
    };
    try testing.expectEqualStrings("0123abc", try branchOf(&fs, .{ .cwd = "/r/sub/x", .windows = false }));
}

test "network and device targets are refused without touching them" {
    const entries = [_]FakeFs.Entry{
        .{ .path = "C:\\w\\.git", .content = "gitdir: //attacker/share/repo\n" },
        .{ .path = "D:\\w\\.git", .content = "gitdir: \\\\?\\C:\\x\n" },
    };
    var out: [64]u8 = undefined;
    var fs = FakeFs{ .entries = &entries };
    try testing.expectEqualStrings("", findBranch(&fs, .{ .cwd = "C:\\w", .windows = true }, &out));
    try testing.expectEqual(@as(usize, 1), fs.reads);
    fs.reads = 0;
    try testing.expectEqualStrings("", findBranch(&fs, .{ .cwd = "D:\\w", .windows = true }, &out));
    try testing.expectEqual(@as(usize, 1), fs.reads);
    fs.reads = 0;
    try testing.expectEqualStrings("", findBranch(&fs, .{ .cwd = "\\\\server\\share\\repo", .windows = true }, &out));
    try testing.expectEqualStrings("", findBranch(&fs, .{ .cwd = "//server/share/repo", .windows = true }, &out));
    try testing.expectEqualStrings("", findBranch(&fs, .{ .cwd = "C:\\w", .git_dir = "\\\\server\\share", .windows = true }, &out));
    try testing.expectEqual(@as(usize, 0), fs.reads);
}

test "unusual .git entries stop the search" {
    const fs = [_]FakeFs.Entry{
        .{ .path = "/a/.git" },
        .{ .path = "/a/.git/HEAD", .content = "ref: refs/heads/outer\n" },
        .{ .path = "/a/b/.git", .other = true },
        .{ .path = "/a/c/.git", .content = "not a gitdir line" },
        .{ .path = "/a/d/.git" },
        .{ .path = "/a/e/.git" },
        .{ .path = "/a/e/.git/HEAD" },
    };
    try testing.expectEqualStrings("outer", try branchOf(&fs, .{ .cwd = "/a/x", .windows = false }));
    try testing.expectEqualStrings("", try branchOf(&fs, .{ .cwd = "/a/b", .windows = false }));
    try testing.expectEqualStrings("", try branchOf(&fs, .{ .cwd = "/a/c", .windows = false }));
    try testing.expectEqualStrings("", try branchOf(&fs, .{ .cwd = "/a/d", .windows = false }));
    try testing.expectEqualStrings("", try branchOf(&fs, .{ .cwd = "/a/e", .windows = false }));
}

test "GIT_DIR and GIT_CEILING_DIRECTORIES" {
    const fs = [_]FakeFs.Entry{
        .{ .path = "/home/u/.git" },
        .{ .path = "/home/u/.git/HEAD", .content = "ref: refs/heads/dotfiles\n" },
        .{ .path = "/srv/bare/HEAD", .content = "ref: refs/heads/elsewhere\n" },
        .{ .path = "/home/u/proj/rel/HEAD", .content = "ref: refs/heads/relative\n" },
    };
    try testing.expectEqualStrings("dotfiles", try branchOf(&fs, .{ .cwd = "/home/u/proj", .windows = false }));
    try testing.expectEqualStrings("", try branchOf(&fs, .{ .cwd = "/home/u/proj", .ceilings = "/tmp:/home/u/", .windows = false }));
    try testing.expectEqualStrings("dotfiles", try branchOf(&fs, .{ .cwd = "/home/u", .ceilings = "/home/u", .windows = false }));
    try testing.expectEqualStrings("elsewhere", try branchOf(&fs, .{ .cwd = "/home/u/proj", .git_dir = "/srv/bare", .windows = false }));
    try testing.expectEqualStrings("relative", try branchOf(&fs, .{ .cwd = "/home/u/proj", .git_dir = "rel", .windows = false }));
    try testing.expectEqualStrings("", try branchOf(&fs, .{ .cwd = "/home/u/proj", .git_dir = "/nowhere", .windows = false }));
}

fn filled(buf: []u8, prefix: []const u8, fill: u8, total: usize, suffix: []const u8) []const u8 {
    @memcpy(buf[0..prefix.len], prefix);
    @memset(buf[prefix.len .. total - suffix.len], fill);
    @memcpy(buf[total - suffix.len .. total], suffix);
    return buf[0..total];
}

test "oversized HEAD and .git files are refused, not cut" {
    var b1: [2048]u8 = undefined;
    var b2: [2048]u8 = undefined;
    var b3: [2048]u8 = undefined;
    var b4: [2048]u8 = undefined;
    // HEAD: 513 bytes is refused; exactly 512 is read.
    const head_over = filled(&b1, "ref: refs/heads/", 'b', head_cap + 1, "");
    const head_at_limit = filled(&b2, "ref: refs/heads/topic\n", ' ', head_cap, "");
    // .git file: a gitdir line padded past 1024 bytes would otherwise be cut to a shorter, wrong path.
    const gitfile_over = filled(&b3, "gitdir: /r/real", ' ', gitfile_cap + 1, "x");
    const gitfile_at_limit = filled(&b4, "gitdir: /r/real", ' ', gitfile_cap, "");
    const fs = [_]FakeFs.Entry{
        .{ .path = "/a/.git" },
        .{ .path = "/a/.git/HEAD", .content = head_over },
        .{ .path = "/b/.git" },
        .{ .path = "/b/.git/HEAD", .content = head_at_limit },
        .{ .path = "/c/.git", .content = gitfile_over },
        .{ .path = "/d/.git", .content = gitfile_at_limit },
        .{ .path = "/r/real/HEAD", .content = "ref: refs/heads/real\n" },
    };
    try testing.expectEqualStrings("", try branchOf(&fs, .{ .cwd = "/a", .windows = false }));
    try testing.expectEqualStrings("topic", try branchOf(&fs, .{ .cwd = "/b", .windows = false }));
    try testing.expectEqualStrings("", try branchOf(&fs, .{ .cwd = "/c", .windows = false }));
    try testing.expectEqualStrings("real", try branchOf(&fs, .{ .cwd = "/d", .windows = false }));
}

test "the walk up is bounded" {
    var deep_buf: [128]u8 = undefined;
    var n: usize = 0;
    deep_buf[n] = '/';
    n += 1;
    for (0..40) |_| {
        deep_buf[n] = 'd';
        deep_buf[n + 1] = '/';
        n += 2;
    }
    const deep = deep_buf[0..n];
    var out: [64]u8 = undefined;
    var fs = FakeFs{ .entries = &.{} };
    try testing.expectEqualStrings("", findBranch(&fs, .{ .cwd = deep, .windows = false }, &out));
    try testing.expectEqual(@as(usize, max_walk), fs.reads);
}

test "windows drive root and case-insensitive ceiling" {
    const fs = [_]FakeFs.Entry{
        .{ .path = "C:\\.git" },
        .{ .path = "C:\\.git\\HEAD", .content = "ref: refs/heads/drive\n" },
    };
    try testing.expectEqualStrings("drive", try branchOf(&fs, .{ .cwd = "C:\\Users\\u", .windows = true }));
    try testing.expectEqualStrings("drive", try branchOf(&fs, .{ .cwd = "C:\\", .windows = true }));
    try testing.expectEqualStrings("", try branchOf(&fs, .{ .cwd = "C:\\Users\\u\\p", .ceilings = "c:/users", .windows = true }));
    try testing.expectEqualStrings("", try branchOf(&fs, .{ .cwd = "C:", .windows = true }));
}
