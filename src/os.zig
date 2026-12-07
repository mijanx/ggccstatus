//! The only module that talks to the operating system. Windows: direct kernel32 calls.
//! Linux: raw syscalls. No libc, no std I/O, no allocation, no network, no subprocess.
const std = @import("std");
const builtin = @import("builtin");
const git = @import("git.zig");
const scan = @import("scan.zig");

pub const is_windows = builtin.os.tag == .windows;

const win = struct {
    const HANDLE = ?*anyopaque;
    const FILETIME = extern struct { lo: u32, hi: u32 };
    extern "kernel32" fn GetStdHandle(nStdHandle: u32) callconv(.winapi) HANDLE;
    extern "kernel32" fn ReadFile(h: HANDLE, buf: [*]u8, len: u32, read: *u32, overlapped: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn WriteFile(h: HANDLE, buf: [*]const u8, len: u32, written: *u32, overlapped: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn ExitProcess(code: u32) callconv(.winapi) noreturn;
    extern "kernel32" fn GetFileType(h: HANDLE) callconv(.winapi) u32;
    extern "kernel32" fn GetCommandLineW() callconv(.winapi) [*:0]const u16;
    extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, size: u32) callconv(.winapi) u32;
    extern "kernel32" fn GetSystemTimeAsFileTime(ft: *FILETIME) callconv(.winapi) void;
    extern "kernel32" fn GetFileAttributesW(path: [*:0]const u16) callconv(.winapi) u32;
    extern "kernel32" fn GetDriveTypeW(root: [*:0]const u16) callconv(.winapi) u32;
    extern "kernel32" fn GetLastError() callconv(.winapi) u32;
    extern "kernel32" fn CreateFileW(
        path: [*:0]const u16,
        access: u32,
        share: u32,
        security: ?*anyopaque,
        disposition: u32,
        flags: u32,
        template: HANDLE,
    ) callconv(.winapi) HANDLE;
    extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) i32;
    extern "kernel32" fn SetErrorMode(mode: u32) callconv(.winapi) u32;
    extern "kernel32" fn GetConsoleMode(h: HANDLE, mode: *u32) callconv(.winapi) i32;

    const STD_INPUT_HANDLE: u32 = @bitCast(@as(i32, -10));
    const STD_OUTPUT_HANDLE: u32 = @bitCast(@as(i32, -11));
    const INVALID_HANDLE: usize = std.math.maxInt(usize);
    const FILE_TYPE_DISK = 1;
    const FILE_TYPE_PIPE = 3;
    const INVALID_FILE_ATTRIBUTES: u32 = 0xFFFF_FFFF;
    const FILE_ATTRIBUTE_DIRECTORY: u32 = 0x10;
    const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
    /// OFFLINE and RECALL_ON_DATA_ACCESS: cloud placeholders that reading would download.
    const FILE_ATTRIBUTE_NOT_LOCAL: u32 = 0x1000 | 0x400000;
    const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;
    /// Asks for an explicit impersonation level; with no level bits set that level is anonymous,
    /// so if the path turns out to be a pipe its server cannot impersonate us.
    const SECURITY_SQOS_PRESENT: u32 = 0x0010_0000;
    const SEM_FAILCRITICALERRORS: u32 = 0x1;
    const ERROR_MORE_DATA = 234;
    const MAX_PATH = 260;
    const ERROR_FILE_NOT_FOUND = 2;
    const ERROR_PATH_NOT_FOUND = 3;
    const GENERIC_READ: u32 = 0x8000_0000;
    const FILE_SHARE_ALL: u32 = 0x7;
    const OPEN_EXISTING: u32 = 3;
    const FILE_ATTRIBUTE_NORMAL: u32 = 0x80;
    const DRIVE_REMOVABLE = 2;
    const DRIVE_FIXED = 3;
    const DRIVE_RAMDISK = 6;
};

const linux = std.os.linux;

/// Result of a raw Linux syscall as a signed value: negative means -errno.
fn rc(v: usize) isize {
    return @bitCast(v);
}

const EINTR: isize = 4;
const EAGAIN: isize = 11; // the same number on x86_64 and aarch64
const ENOENT: isize = 2;
const ENOTDIR: isize = 20;

// ---- process start (Linux hands these to main; Windows asks the kernel when needed) -----------

var posix_args: []const [*:0]const u8 = &.{};
var posix_env: []const [*:0]const u8 = &.{};

pub fn initPosix(args: []const [*:0]const u8, environ: []const [*:0]const u8) void {
    posix_args = args;
    posix_env = environ;
}

// ---- standard streams -------------------------------------------------------------------------

/// True when stdin is an interactive console rather than a pipe or file.
pub fn stdinIsConsole() bool {
    if (is_windows) {
        // GetConsoleMode succeeds only on a real console handle. (The file type alone is not
        // enough: the null device is a character device too.)
        var mode: u32 = 0;
        return win.GetConsoleMode(win.GetStdHandle(win.STD_INPUT_HANDLE), &mode) != 0;
    }
    // TCGETS succeeds only on a terminal. The buffer is larger than any termios layout.
    var termios: [64]u8 align(8) = undefined;
    const TCGETS = 0x5401;
    return rc(linux.ioctl(0, TCGETS, @intFromPtr(&termios))) == 0;
}

/// Read stdin until end of input or until `buf` is full; anything beyond is drained and discarded
/// so the writer never blocks on a full pipe. Returns the number of bytes stored.
pub fn readStdin(buf: []u8) usize {
    var n: usize = 0;
    var scratch: [4096]u8 = undefined;
    if (is_windows) {
        const h = win.GetStdHandle(win.STD_INPUT_HANDLE);
        // On a pipe, a successful zero-byte read is a zero-length write by the other side, not the
        // end of input (that arrives as a failed read). On a file it is the end. Allow a few.
        const is_pipe = win.GetFileType(h) == win.FILE_TYPE_PIPE;
        var empty_reads: u32 = 0;
        while (true) {
            const dst: []u8 = if (n < buf.len) buf[n..] else &scratch;
            var got: u32 = 0;
            if (win.ReadFile(h, dst.ptr, @intCast(@min(dst.len, 1 << 20)), &got, null) == 0) {
                // A message-mode pipe reports a message larger than the buffer this way; the
                // bytes it did deliver are valid and the rest follows.
                if (win.GetLastError() != win.ERROR_MORE_DATA) break;
            }
            if (got == 0) {
                empty_reads += 1;
                if (!is_pipe or empty_reads > 16) break;
                continue;
            }
            if (n < buf.len) n += got;
        }
    } else {
        // A parent may hand over a non-blocking stdin (O_NONBLOCK belongs to the open file, which
        // the parent shares). A read then fails with EAGAIN until data arrives; that is not the end
        // of input, so wait for it. The cap only guards against a descriptor that keeps reporting
        // itself ready without ever delivering anything.
        var waits: u32 = 0;
        while (true) {
            const dst: []u8 = if (n < buf.len) buf[n..] else &scratch;
            const r = rc(linux.read(0, dst.ptr, dst.len));
            if (r == -EINTR) continue;
            if (r == -EAGAIN and waits < 1024) {
                waits += 1;
                var fds = [_]linux.pollfd{.{ .fd = 0, .events = linux.POLL.IN }};
                const pr = rc(linux.ppoll(&fds, 1, null, null));
                if (pr < 0 and pr != -EINTR) break;
                continue;
            }
            if (r <= 0) break;
            waits = 0;
            if (n < buf.len) n += @intCast(r);
        }
    }
    return n;
}

pub fn writeStdout(bytes: []const u8) void {
    var off: usize = 0;
    if (is_windows) {
        const h = win.GetStdHandle(win.STD_OUTPUT_HANDLE);
        while (off < bytes.len) {
            var put: u32 = 0;
            if (win.WriteFile(h, bytes.ptr + off, @intCast(bytes.len - off), &put, null) == 0 or put == 0) break;
            off += put;
        }
    } else {
        while (off < bytes.len) {
            const r = rc(linux.write(1, bytes.ptr + off, bytes.len - off));
            if (r == -EINTR) continue;
            if (r <= 0) break;
            off += @intCast(r);
        }
    }
}

pub fn exit(code: u8) noreturn {
    if (is_windows) win.ExitProcess(code);
    linux.exit_group(code);
}

// ---- clock ------------------------------------------------------------------------------------

/// Wall-clock time in Unix seconds.
pub fn now() i64 {
    if (is_windows) {
        var ft: win.FILETIME = undefined;
        win.GetSystemTimeAsFileTime(&ft);
        const ticks: i64 = @bitCast((@as(u64, ft.hi) << 32) | ft.lo);
        return @divFloor(ticks - 116_444_736_000_000_000, 10_000_000);
    }
    var ts: linux.timespec = undefined;
    if (rc(linux.clock_gettime(.REALTIME, &ts)) != 0) return 0;
    return @intCast(ts.sec);
}

// ---- text conversion --------------------------------------------------------------------------

fn wlit(comptime s: []const u8) [s.len:0]u16 {
    var out: [s.len:0]u16 = undefined;
    for (s, 0..) |ch, i| out[i] = ch;
    return out;
}

/// UTF-16 to UTF-8; unpaired surrogates become U+FFFD. Returns null if `out` is too small.
fn utf16ToUtf8(src: []const u16, out: []u8) ?[]u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < src.len) : (i += 1) {
        var cp: u21 = src[i];
        if (cp >= 0xD800 and cp <= 0xDBFF) {
            if (i + 1 < src.len and src[i + 1] >= 0xDC00 and src[i + 1] <= 0xDFFF) {
                cp = 0x10000 + ((cp - 0xD800) << 10) + (src[i + 1] - 0xDC00);
                i += 1;
            } else cp = 0xFFFD;
        } else if (cp >= 0xDC00 and cp <= 0xDFFF) cp = 0xFFFD;
        var enc: [4]u8 = undefined;
        const len = scan.encodeUtf8(cp, &enc);
        if (len > out.len - n) return null;
        @memcpy(out[n..][0..len], enc[0..len]);
        n += len;
    }
    return out[0..n];
}

/// UTF-8 to zero-terminated UTF-16. Returns null on invalid input, an embedded NUL, or overflow.
fn utf8ToUtf16Z(src: []const u8, out: []u16) ?[*:0]const u16 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < src.len) {
        const b0 = src[i];
        var cp: u21 = 0;
        var need: usize = 0;
        if (b0 == 0) return null;
        if (b0 < 0x80) {
            cp = b0;
        } else if (b0 & 0xE0 == 0xC0) {
            cp = b0 & 0x1F;
            need = 1;
        } else if (b0 & 0xF0 == 0xE0) {
            cp = b0 & 0x0F;
            need = 2;
        } else if (b0 & 0xF8 == 0xF0) {
            cp = b0 & 0x07;
            need = 3;
        } else return null;
        if (src.len - i <= need) return null;
        for (src[i + 1 ..][0..need]) |b| {
            if (b & 0xC0 != 0x80) return null;
            cp = (cp << 6) | (b & 0x3F);
        }
        i += need + 1;
        // Overlong forms are refused: "\xC0\x80" would otherwise smuggle in a NUL and cut the path short.
        const min: u21 = switch (need) {
            1 => 0x80,
            2 => 0x800,
            3 => 0x10000,
            else => 1,
        };
        if (cp < min or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF)) return null;
        if (cp >= 0x10000) {
            if (out.len - n < 3) return null;
            const v = cp - 0x10000;
            out[n] = @intCast(0xD800 + (v >> 10));
            out[n + 1] = @intCast(0xDC00 + (v & 0x3FF));
            n += 2;
        } else {
            if (out.len - n < 2) return null;
            out[n] = @intCast(cp);
            n += 1;
        }
    }
    out[n] = 0;
    return @ptrCast(out.ptr);
}

// ---- environment ------------------------------------------------------------------------------

pub const EnvValue = union(enum) {
    /// Not set, or set to the empty string.
    unset,
    /// Set, but longer than the buffer offered (or not representable).
    too_long,
    value: []const u8,
};

/// Look up an environment variable, copying its value into `buf`.
pub fn env(comptime name: []const u8, buf: []u8) EnvValue {
    if (is_windows) {
        const wname = comptime wlit(name);
        var wbuf: [1024]u16 = undefined;
        const n = win.GetEnvironmentVariableW(&wname, &wbuf, wbuf.len);
        if (n == 0) return .unset;
        if (n >= wbuf.len) return .too_long;
        const utf8 = utf16ToUtf8(wbuf[0..n], buf) orelse return .too_long;
        return .{ .value = utf8 };
    }
    for (posix_env) |entry| {
        const line = std.mem.span(entry);
        if (line.len > name.len and line[name.len] == '=' and std.mem.eql(u8, line[0..name.len], name)) {
            const value = line[name.len + 1 ..];
            if (value.len == 0) return .unset;
            if (value.len > buf.len) return .too_long;
            @memcpy(buf[0..value.len], value);
            return .{ .value = buf[0..value.len] };
        }
    }
    return .unset;
}

/// The value, or null when unset or too long. For settings where "too long" can safely mean "ignore".
pub fn getenv(comptime name: []const u8, buf: []u8) ?[]const u8 {
    return switch (env(name, buf)) {
        .value => |v| v,
        else => null,
    };
}

/// True when the variable is set to anything non-empty, however long.
pub fn envIsSet(comptime name: []const u8) bool {
    var one: [1]u8 = undefined;
    return env(name, &one) != .unset;
}

// ---- arguments --------------------------------------------------------------------------------

/// Iterates the arguments after the program name. Each argument is copied into the caller's buffer;
/// anything outside ASCII becomes '?', which no valid flag contains, and an argument longer than
/// the buffer is returned as a single '?'.
pub const Args = struct {
    index: usize = 1,
    windows: ?WinArgs = null,

    pub fn next(self: *Args, buf: []u8) ?[]const u8 {
        if (is_windows) {
            if (self.windows == null) self.windows = WinArgs.init(win.GetCommandLineW());
            return self.windows.?.next(buf);
        }
        if (self.index >= posix_args.len) return null;
        const arg = std.mem.span(posix_args[self.index]);
        self.index += 1;
        if (arg.len > buf.len) {
            buf[0] = '?';
            return buf[0..1];
        }
        for (arg, 0..) |ch, i| buf[i] = if (ch < 0x80) ch else '?';
        return buf[0..arg.len];
    }
};

/// Splits a Windows command line the way the C runtime does (the rules every Windows program's
/// argv follows). Pure, so it is tested on every platform.
pub const WinArgs = struct {
    cmd: [*:0]const u16,
    pos: usize = 0,

    fn isWs(u: u16) bool {
        return u == ' ' or u == '\t';
    }

    /// Positions the iterator after the program name: quoted up to the closing quote, otherwise
    /// up to whitespace.
    pub fn init(cmd: [*:0]const u16) WinArgs {
        var self = WinArgs{ .cmd = cmd };
        if (cmd[self.pos] == '"') {
            self.pos += 1;
            while (cmd[self.pos] != 0 and cmd[self.pos] != '"') self.pos += 1;
            if (cmd[self.pos] == '"') self.pos += 1;
        }
        while (cmd[self.pos] != 0 and !isWs(cmd[self.pos])) self.pos += 1;
        return self;
    }

    pub fn next(self: *WinArgs, buf: []u8) ?[]const u8 {
        while (isWs(self.cmd[self.pos])) self.pos += 1;
        if (self.cmd[self.pos] == 0) return null;

        // Backslashes are literal unless they precede a quote: 2n backslashes and a quote give n
        // backslashes and toggle quoting; 2n+1 give n backslashes and a literal quote.
        var n: usize = 0;
        var in_quotes = false;
        while (true) {
            const u = self.cmd[self.pos];
            if (u == 0 or (!in_quotes and isWs(u))) break;
            if (u == '\\') {
                var count: usize = 0;
                while (self.cmd[self.pos] == '\\') : (self.pos += 1) count += 1;
                const before_quote = self.cmd[self.pos] == '"';
                var k: usize = 0;
                while (k < (if (before_quote) count / 2 else count)) : (k += 1) {
                    if (n < buf.len) buf[n] = '\\';
                    n += 1;
                }
                if (before_quote) {
                    if (count % 2 == 1) {
                        if (n < buf.len) buf[n] = '"';
                        n += 1;
                    } else in_quotes = !in_quotes;
                    self.pos += 1;
                }
                continue;
            }
            if (u == '"') {
                if (in_quotes and self.cmd[self.pos + 1] == '"') {
                    // "" inside quotes is a literal quote.
                    if (n < buf.len) buf[n] = '"';
                    n += 1;
                    self.pos += 2;
                } else {
                    in_quotes = !in_quotes;
                    self.pos += 1;
                }
                continue;
            }
            if (n < buf.len) buf[n] = if (u < 0x80) @intCast(u) else '?';
            n += 1;
            self.pos += 1;
        }
        if (n > buf.len) {
            buf[0] = '?';
            return buf[0..1];
        }
        return buf[0..n];
    }
};

// ---- files (only for the git branch reader) ---------------------------------------------------

/// Reads small regular files for the git reader and nothing else. What it refuses is listed in
/// PLAN.md 6.5; in short: anything that is not a plain local file the current user owns.
pub const Fs = struct {
    /// Linux: the effective user id that every file must belong to. Read once, by `init`. No
    /// default, so that `Fs{}` cannot compile and silently mean "owned by root".
    me: u32,

    pub fn init() Fs {
        return .{ .me = if (is_windows) 0 else linux.geteuid() };
    }

    pub fn read(self: Fs, path: []const u8, buf: []u8) git.ReadResult {
        return if (is_windows) readWindows(path, buf) else readLinux(self.me, path, buf);
    }

    fn readWindows(path: []const u8, buf: []u8) git.ReadResult {
        // Only local drive-letter paths; the caller has already refused UNC and device forms.
        // Paths of MAX_PATH - 1 bytes or more are refused rather than probed: the API reports an
        // over-long path as "not found", which would send the search on to a parent directory's
        // repository. Counting bytes is stricter than counting characters, which is fine here.
        if (path.len < 3 or path[1] != ':' or path.len >= win.MAX_PATH - 1) return .other;
        var root = [_:0]u16{ path[0], ':', '\\' };
        switch (win.GetDriveTypeW(&root)) {
            win.DRIVE_FIXED, win.DRIVE_REMOVABLE, win.DRIVE_RAMDISK => {},
            else => return .other,
        }
        var wide: [win.MAX_PATH + 1]u16 = undefined;
        const wpath = utf8ToUtf16Z(path, &wide) orelse return .other;
        // An empty card reader must not put up a "no disk in drive" dialog. The mode inherited
        // from the parent is kept and only this flag added.
        const inherited = win.SetErrorMode(win.SEM_FAILCRITICALERRORS);
        _ = win.SetErrorMode(inherited | win.SEM_FAILCRITICALERRORS);
        const attrs = win.GetFileAttributesW(wpath);
        if (attrs == win.INVALID_FILE_ATTRIBUTES) {
            return switch (win.GetLastError()) {
                win.ERROR_FILE_NOT_FOUND, win.ERROR_PATH_NOT_FOUND => .not_found,
                else => .other,
            };
        }
        // Symlinks and junctions can lead to the network or to a pipe, and cloud placeholders
        // would be downloaded by a read. None of them is followed.
        if (attrs & (win.FILE_ATTRIBUTE_REPARSE_POINT | win.FILE_ATTRIBUTE_NOT_LOCAL) != 0) return .other;
        if (attrs & win.FILE_ATTRIBUTE_DIRECTORY != 0) return .is_dir;
        const h = win.CreateFileW(
            wpath,
            win.GENERIC_READ,
            win.FILE_SHARE_ALL,
            null,
            win.OPEN_EXISTING,
            win.FILE_ATTRIBUTE_NORMAL | win.FILE_FLAG_OPEN_REPARSE_POINT | win.SECURITY_SQOS_PRESENT,
            null,
        );
        if (@intFromPtr(h) == win.INVALID_HANDLE or h == null) return .other;
        defer _ = win.CloseHandle(h);
        if (win.GetFileType(h) != win.FILE_TYPE_DISK) return .other;
        var got: u32 = 0;
        if (win.ReadFile(h, buf.ptr, @intCast(buf.len), &got, null) == 0) return .other;
        return .{ .ok = got };
    }

    const AT_NO_AUTOMOUNT: u32 = 0x800;
    const AT_EMPTY_PATH: u32 = 0x1000;

    /// `me` is the user every file must belong to (the effective user id; a parameter so that the
    /// ownership rule can be tested without a second account).
    fn readLinux(me: u32, path: []const u8, buf: []u8) git.ReadResult {
        var zbuf: [git.max_path + 1]u8 = undefined;
        if (path.len > git.max_path or std.mem.indexOfScalar(u8, path, 0) != null) return .other;
        @memcpy(zbuf[0..path.len], path);
        zbuf[path.len] = 0;
        const zpath: [*:0]const u8 = @ptrCast(&zbuf);

        var st: linux.Statx = undefined;
        const sr = rc(linux.statx(linux.AT.FDCWD, zpath, AT_NO_AUTOMOUNT, .{ .TYPE = true, .UID = true }, &st));
        if (sr == -ENOENT or sr == -ENOTDIR) return .not_found;
        if (sr != 0) return .other;
        // Like git's own safe-directory rule: a repository someone else owns is not ours to read.
        if (st.uid != me) return .other;
        const kind = st.mode & linux.S.IFMT;
        if (kind == linux.S.IFDIR) return .is_dir;
        if (kind != linux.S.IFREG) return .other;

        // Non-blocking, so that a file swapped for a pipe after the check cannot hang us; then
        // the same checks again on the handle that was actually opened.
        const fd_rc = rc(linux.openat(linux.AT.FDCWD, zpath, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true, .NOCTTY = true }, 0));
        if (fd_rc < 0) return .other;
        const fd: linux.fd_t = @intCast(fd_rc);
        defer _ = linux.close(fd);
        if (rc(linux.statx(fd, "", AT_EMPTY_PATH, .{ .TYPE = true, .UID = true, .SIZE = true }, &st)) != 0) return .other;
        if (st.uid != me or st.mode & linux.S.IFMT != linux.S.IFREG) return .other;
        while (true) {
            const r = rc(linux.read(fd, buf.ptr, buf.len));
            if (r == -EINTR) continue;
            if (r < 0) return .other;
            return fileRead(@intCast(r), buf.len, st.size);
        }
    }

    fn fileRead(n: usize, buf_len: usize, size: u64) git.ReadResult {
        if (n < buf_len and n != size) return .other;
        return .{ .ok = n };
    }
};

// ---------------------------------------------------------------------------------------------

const testing = std.testing;

/// A scratch directory under /tmp for the Linux file-reader tests, removed by `deinit`.
const LinuxScratch = struct {
    dir: [64]u8 = undefined,
    len: usize = 0,
    made: [16][96]u8 = undefined,
    made_len: [16]usize = undefined,
    made_dir: [16]bool = undefined,
    count: usize = 0,

    fn init() !LinuxScratch {
        var self: LinuxScratch = .{};
        const name = try std.fmt.bufPrint(&self.dir, "/tmp/ggcc-os-test-{d}-{d}", .{ linux.getpid(), now() });
        self.len = name.len;
        self.dir[self.len] = 0;
        // A failure here fails the test rather than skipping it: a skipped ownership test would
        // read as a pass.
        if (rc(linux.mkdirat(linux.AT.FDCWD, @ptrCast(&self.dir), 0o700)) != 0) return error.TestSetupFailed;
        return self;
    }

    fn path(self: *LinuxScratch, name: []const u8, out: []u8) [:0]const u8 {
        const p = std.fmt.bufPrint(out[0 .. out.len - 1], "{s}/{s}", .{ self.dir[0..self.len], name }) catch unreachable;
        out[p.len] = 0;
        return out[0..p.len :0];
    }

    fn remember(self: *LinuxScratch, p: []const u8, is_dir: bool) void {
        @memcpy(self.made[self.count][0..p.len], p);
        self.made[self.count][p.len] = 0;
        self.made_len[self.count] = p.len;
        self.made_dir[self.count] = is_dir;
        self.count += 1;
    }

    fn file(self: *LinuxScratch, name: []const u8, content: []const u8) !void {
        var buf: [96]u8 = undefined;
        const p = self.path(name, &buf);
        const fd = rc(linux.openat(linux.AT.FDCWD, p, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o600));
        if (fd < 0) return error.TestSetupFailed;
        defer _ = linux.close(@intCast(fd));
        if (rc(linux.write(@intCast(fd), content.ptr, content.len)) != content.len) return error.TestSetupFailed;
        self.remember(p, false);
    }

    fn mkdir(self: *LinuxScratch, name: []const u8) !void {
        var buf: [96]u8 = undefined;
        const p = self.path(name, &buf);
        if (rc(linux.mkdirat(linux.AT.FDCWD, p, 0o700)) != 0) return error.TestSetupFailed;
        self.remember(p, true);
    }

    fn fifo(self: *LinuxScratch, name: []const u8) !void {
        var buf: [96]u8 = undefined;
        const p = self.path(name, &buf);
        if (rc(linux.mknodat(linux.AT.FDCWD, p, linux.S.IFIFO | 0o600, 0)) != 0) return error.TestSetupFailed;
        self.remember(p, false);
    }

    fn symlink(self: *LinuxScratch, target: [:0]const u8, name: []const u8) !void {
        var buf: [96]u8 = undefined;
        const p = self.path(name, &buf);
        if (rc(linux.symlinkat(target, linux.AT.FDCWD, p)) != 0) return error.TestSetupFailed;
        self.remember(p, false);
    }

    fn deinit(self: *LinuxScratch) void {
        var i = self.count;
        while (i > 0) {
            i -= 1;
            const p: [*:0]const u8 = @ptrCast(&self.made[i]);
            _ = linux.unlinkat(linux.AT.FDCWD, p, if (self.made_dir[i]) linux.AT.REMOVEDIR else 0);
        }
        _ = linux.unlinkat(linux.AT.FDCWD, @ptrCast(&self.dir), linux.AT.REMOVEDIR);
    }
};

test "a short read of a larger file is refused, not returned as a cut prefix" {
    try testing.expectEqual(git.ReadResult{ .ok = 4 }, Fs.fileRead(4, 4, 20));
    try testing.expectEqual(git.ReadResult{ .ok = 0 }, Fs.fileRead(0, 8, 0));
    try testing.expectEqual(git.ReadResult{ .ok = 8 }, Fs.fileRead(8, 8, 8));
    try testing.expectEqual(git.ReadResult.other, Fs.fileRead(3, 10, 10));
    try testing.expectEqual(git.ReadResult.other, Fs.fileRead(0, 8, 5));
}

test "readLinux returns fileRead instead of a raw byte count" {
    const src = @embedFile("os.zig");
    const start = std.mem.indexOf(u8, src, "fn readLinux(") orelse return error.TestUnexpectedResult;
    const end = std.mem.indexOfPos(u8, src, start, "\n    fn fileRead(") orelse return error.TestUnexpectedResult;
    const body = src[start..end];
    if (std.mem.indexOf(u8, body, "return fileRead(") == null or std.mem.indexOf(u8, body, "return .{ .ok") != null) {
        std.debug.print("readLinux must return fileRead(...). A raw return of .ok is the pre-88e88bb bug: a short read of a larger file was returned as a cut prefix.\n", .{});
        return error.TestUnexpectedResult;
    }
}

test "Linux file reader: kinds of path, ownership and size limits" {
    if (is_windows) return error.SkipZigTest;
    var t = try LinuxScratch.init();
    defer t.deinit();
    try t.mkdir("repo");
    try t.mkdir("repo/.git");
    try t.file("repo/.git/HEAD", "ref: refs/heads/main\n");
    try t.fifo("fifo");
    var head_buf: [96]u8 = undefined;
    const head = t.path("repo/.git/HEAD", &head_buf);
    try t.symlink(head, "link-to-head");
    try t.symlink("/dev/zero", "link-to-device");

    const me = linux.geteuid();
    const someone_else = me +% 1;
    var p: [96]u8 = undefined;
    var buf: [513]u8 = undefined;

    try testing.expectEqual(git.ReadResult.is_dir, Fs.readLinux(me, t.path("repo/.git", &p), &buf));
    switch (Fs.readLinux(me, t.path("repo/.git/HEAD", &p), &buf)) {
        .ok => |n| try testing.expectEqualStrings("ref: refs/heads/main\n", buf[0..n]),
        else => return error.TestUnexpectedResult,
    }
    // The ownership rule, for a directory and for a file: owned by anyone else means refused.
    try testing.expectEqual(git.ReadResult.other, Fs.readLinux(someone_else, t.path("repo/.git", &p), &buf));
    try testing.expectEqual(git.ReadResult.other, Fs.readLinux(someone_else, t.path("repo/.git/HEAD", &p), &buf));
    try testing.expectEqual(git.ReadResult.not_found, Fs.readLinux(me, t.path("repo/missing", &p), &buf));
    // A path that runs through a regular file is "not found", so the search goes on upwards.
    try testing.expectEqual(git.ReadResult.not_found, Fs.readLinux(me, t.path("repo/.git/HEAD/x", &p), &buf));
    // Neither a FIFO nor a device is read; neither may block.
    try testing.expectEqual(git.ReadResult.other, Fs.readLinux(me, t.path("fifo", &p), &buf));
    try testing.expectEqual(git.ReadResult.other, Fs.readLinux(me, t.path("link-to-device", &p), &buf));
    // A symlink to one of our own regular files is followed (PLAN.md 6.5 lists this as residual).
    try testing.expect(Fs.readLinux(me, t.path("link-to-head", &p), &buf) == .ok);
    // Paths the kernel would read differently from what was asked are refused before any call.
    try testing.expectEqual(git.ReadResult.other, Fs.readLinux(me, "/tmp/a\x00b", &buf));
    var long: [git.max_path + 1]u8 = undefined;
    @memset(&long, 'x');
    long[0] = '/';
    try testing.expectEqual(git.ReadResult.other, Fs.readLinux(me, &long, &buf));
    // A buffer smaller than the file: the read fills it, and the caller sees that it is full.
    var small: [4]u8 = undefined;
    switch (Fs.readLinux(me, t.path("repo/.git/HEAD", &p), &small)) {
        .ok => |n| try testing.expectEqual(@as(usize, 4), n),
        else => return error.TestUnexpectedResult,
    }
}

fn expectArgs(comptime cmd: []const u8, expected: []const []const u8) !void {
    var it = WinArgs.init(std.unicode.utf8ToUtf16LeStringLiteral(cmd));
    var buf: [32]u8 = undefined;
    for (expected) |want| {
        const got = it.next(&buf) orelse return error.TestExpectedMoreArguments;
        try testing.expectEqualStrings(want, got);
    }
    try testing.expectEqual(@as(?[]const u8, null), it.next(&buf));
}

test "Windows command line: program name forms" {
    try expectArgs("ggccstatus.exe", &.{});
    try expectArgs("ggccstatus.exe   ", &.{});
    try expectArgs("C:/bin/ggccstatus.exe --ascii", &.{"--ascii"});
    try expectArgs("\"C:\\Program Files\\x\\ggccstatus.exe\" --ascii --lines=2", &.{ "--ascii", "--lines=2" });
    try expectArgs("\"unterminated --ascii", &.{});
    try expectArgs("", &.{});
}

test "Windows command line: quoting and backslashes" {
    try expectArgs("p a  b\tc", &.{ "a", "b", "c" });
    try expectArgs("p \"a b\" c", &.{ "a b", "c" });
    try expectArgs("p a\"b c\"d", &.{"ab cd"});
    try expectArgs("p a\\b \\\\c", &.{ "a\\b", "\\\\c" });
    try expectArgs("p \\\"a", &.{"\"a"});
    try expectArgs("p \\\\\"a b\" c", &.{ "\\a b", "c" });
    try expectArgs("p \\\\\\\"a", &.{"\\\"a"});
    try expectArgs("p \"a\"\"b\"", &.{"a\"b"});
    try expectArgs("p \"\"", &.{""});
    try expectArgs("p --segments=ctx+5h", &.{"--segments=ctx+5h"});
}

test "Windows command line: non-ASCII and oversized arguments" {
    try expectArgs("p --bar=\u{661}\u{662} \u{1F600}", &.{ "--bar=??", "??" });
    try expectArgs("p " ++ "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" ++ " b", &.{ "?", "b" });
    try expectArgs("p " ++ "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", &.{"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"});
}

test "UTF-16 to UTF-8" {
    var out: [16]u8 = undefined;
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    try testing.expectEqualStrings("C:\\Users\\\u{e9}\u{1F600}", utf16ToUtf8(L("C:\\Users\\\u{e9}\u{1F600}"), &out).?);
    try testing.expectEqualStrings("a\u{FFFD}b", utf16ToUtf8(&[_]u16{ 'a', 0xD800, 'b' }, &out).?);
    try testing.expectEqualStrings("\u{FFFD}", utf16ToUtf8(&[_]u16{0xDC00}, &out).?);
    try testing.expectEqual(@as(?[]u8, null), utf16ToUtf8(L("12345678901234567"), &out));
    try testing.expectEqualStrings("", utf16ToUtf8(&[_]u16{}, &out).?);
}

test "UTF-8 to UTF-16" {
    var out: [8]u16 = undefined;
    const got = utf8ToUtf16Z("a\u{e9}\u{1F600}", &out).?;
    try testing.expectEqualSlices(u16, &[_]u16{ 'a', 0xE9, 0xD83D, 0xDE00 }, std.mem.span(got));
    try testing.expectEqual(@as(?[*:0]const u16, null), utf8ToUtf16Z("a\x00b", &out));
    try testing.expectEqual(@as(?[*:0]const u16, null), utf8ToUtf16Z("\xff", &out));
    try testing.expectEqual(@as(?[*:0]const u16, null), utf8ToUtf16Z("\xc3", &out));
    try testing.expectEqual(@as(?[*:0]const u16, null), utf8ToUtf16Z("\xed\xa0\x80", &out));
    // Overlong encodings, including the two-byte NUL.
    try testing.expectEqual(@as(?[*:0]const u16, null), utf8ToUtf16Z("C:\\x\xc0\x80y", &out));
    try testing.expectEqual(@as(?[*:0]const u16, null), utf8ToUtf16Z("\xc1\xbf", &out));
    try testing.expectEqual(@as(?[*:0]const u16, null), utf8ToUtf16Z("\xe0\x80\xaf", &out));
    try testing.expectEqual(@as(?[*:0]const u16, null), utf8ToUtf16Z("\xf0\x80\x80\xaf", &out));
    try testing.expectEqual(@as(?[*:0]const u16, null), utf8ToUtf16Z("\xf4\x90\x80\x80", &out));
    try testing.expectEqual(@as(?[*:0]const u16, null), utf8ToUtf16Z("12345678", &out));
    try testing.expect(utf8ToUtf16Z("1234567", &out) != null);
    try testing.expect(utf8ToUtf16Z("", &out) != null);
}
