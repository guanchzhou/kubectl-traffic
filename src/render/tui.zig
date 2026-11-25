/// Raw ANSI terminal backend.
///
/// Uses POSIX syscalls directly (std.c.write / std.posix.read / poll) to
/// avoid the std.Io async abstraction, which is correct for terminal
/// manipulation: ANSI escapes are fire-and-forget synchronous writes to a
/// character device, not async file I/O.
const std = @import("std");
const line = @import("render_line");

pub const Key = enum { quit, none };

// File-scope globals for panic/signal restore.  Written only in init(), cleared
// in deinit() so double-restore is a no-op.
var g_active: std.atomic.Value(bool) = .init(false);
var g_orig_termios: ?std.posix.termios = null;
var g_in_fd: std.posix.fd_t = undefined;

/// Best-effort terminal restore called from the custom panic handler.
/// Safe to call when no TUI is active (g_active == false → returns immediately).
pub fn restoreOnPanic() void {
    if (!g_active.swap(false, .acq_rel)) return;
    // Show cursor + end synchronized update (if active) + leave alt screen.
    _ = std.c.write(std.posix.STDOUT_FILENO, "\x1b[?2026l\x1b[?25h\x1b[?1049l", 22);
    if (g_orig_termios) |o| std.posix.tcsetattr(g_in_fd, .FLUSH, o) catch {};
}

pub fn isActive() bool {
    return g_active.load(.acquire);
}

fn handleTermSignal(sig: std.posix.SIG) callconv(.c) void {
    restoreOnPanic();
    // SA_RESETHAND has already reinstated SIG_DFL; the raised signal stays
    // pending until this handler returns, then terminates the process.
    std.posix.raise(sig) catch {};
}

/// Restore the terminal on SIGTERM/SIGINT/SIGHUP, then re-deliver the signal
/// with its default action.
fn installSignalHandlers() void {
    const act: std.posix.Sigaction = .{
        .handler = .{ .handler = handleTermSignal },
        .mask = std.posix.sigemptyset(),
        .flags = std.posix.SA.RESETHAND,
    };
    std.posix.sigaction(.TERM, &act, null);
    std.posix.sigaction(.INT, &act, null);
    std.posix.sigaction(.HUP, &act, null);
}

fn appendSanitized(allocator: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    var buf: [line.max_span_len]u8 = undefined;
    try out.appendSlice(allocator, line.sanitizeInto(&buf, text));
}

fn appendStyledLines(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    lines_slice: []const line.StyledLine,
    eol: []const u8,
) !void {
    for (lines_slice) |ln| {
        for (ln.spans) |s| {
            try out.appendSlice(allocator, "\x1b[");
            try out.appendSlice(allocator, colorCode(s.color));
            try out.append(allocator, 'm');
            try out.appendSlice(allocator, s.text);
            try out.appendSlice(allocator, "\x1b[0m ");
        }
        try out.appendSlice(allocator, eol);
    }
}

fn writeSanitized(fd: std.posix.fd_t, text: []const u8) !void {
    var buf: [line.max_span_len]u8 = undefined;
    try writeAllRaw(fd, line.sanitizeInto(&buf, text));
}

fn colorCode(c: line.Color) []const u8 {
    return switch (c) {
        .default => "39",
        .dim => "2",
        .green => "32",
        .yellow => "33",
        .red => "31",
        .cyan => "36",
    };
}

pub fn writeAllRaw(fd: std.posix.fd_t, bytes: []const u8) !void {
    var written: usize = 0;
    while (written < bytes.len) {
        const n = std.c.write(fd, bytes.ptr + written, bytes.len - written);
        if (n < 0) {
            if (std.c.errno(n) == .INTR) continue;
            return error.WriteFailed;
        }
        if (n == 0) return error.WriteFailed;
        written += @intCast(n);
    }
}

/// Format an entire TUI frame into `out` using synchronized output
/// (`\x1b[?2026h`...`\x1b[?2026l`), cursor home (`\x1b[H`), per-line erase
/// (`\x1b[K`), and trailing-screen erase (`\x1b[J`) without full-screen clear.
pub fn formatFrame(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    graph_lines: []const line.StyledLine,
    table_lines: []const line.StyledLine,
    title: []const u8,
    status: ?[]const u8,
) !void {
    out.clearRetainingCapacity();
    try out.appendSlice(allocator, "\x1b[?2026h\x1b[H");
    try appendSanitized(allocator, out, title);
    try out.appendSlice(allocator, "\x1b[K\r\n");
    if (status) |s| {
        try out.appendSlice(allocator, "\x1b[31m");
        try appendSanitized(allocator, out, s);
        try out.appendSlice(allocator, "\x1b[0m");
    }
    try out.appendSlice(allocator, "\x1b[K\r\n");
    try appendStyledLines(allocator, out, graph_lines, "\x1b[K\r\n");
    try out.appendSlice(allocator, "\x1b[K\r\n");
    try appendStyledLines(allocator, out, table_lines, "\x1b[K\r\n");
    try out.appendSlice(allocator, "\x1b[J\x1b[?2026l");
}

/// Print a single frame to stdout in plain mode (no alt-screen, no raw mode).
/// Safe for non-tty/piped output. Used by --once.
pub fn printFrame(graph_lines: []const line.StyledLine, table_lines: []const line.StyledLine, title: []const u8) !void {
    const fd = std.posix.STDOUT_FILENO;
    try writeSanitized(fd, title);
    try writeAllRaw(fd, "\n\n");
    for (graph_lines) |ln| {
        for (ln.spans) |s| {
            try writeAllRaw(fd, "\x1b[");
            try writeAllRaw(fd, colorCode(s.color));
            try writeAllRaw(fd, "m");
            try writeAllRaw(fd, s.text);
            try writeAllRaw(fd, "\x1b[0m");
            try writeAllRaw(fd, " ");
        }
        try writeAllRaw(fd, "\n");
    }
    try writeAllRaw(fd, "\n");
    for (table_lines) |ln| {
        for (ln.spans) |s| {
            try writeAllRaw(fd, "\x1b[");
            try writeAllRaw(fd, colorCode(s.color));
            try writeAllRaw(fd, "m");
            try writeAllRaw(fd, s.text);
            try writeAllRaw(fd, "\x1b[0m");
            try writeAllRaw(fd, " ");
        }
        try writeAllRaw(fd, "\n");
    }
}

pub const Tui = struct {
    allocator: std.mem.Allocator,
    frame_buf: std.ArrayList(u8) = .empty,
    out_fd: std.posix.fd_t,
    in_fd: std.posix.fd_t,
    orig_termios: ?std.posix.termios = null,

    pub fn init() !Tui {
        return initWithAllocator(std.heap.page_allocator);
    }

    pub fn initWithAllocator(allocator: std.mem.Allocator) !Tui {
        var t = Tui{
            .allocator = allocator,
            .out_fd = std.posix.STDOUT_FILENO,
            .in_fd = std.posix.STDIN_FILENO,
        };
        // Enable raw mode on stdin so single keypresses arrive without Enter / echo.
        if (std.c.isatty(t.in_fd) != 0) {
            const orig = try std.posix.tcgetattr(t.in_fd);
            t.orig_termios = orig;
            var raw = orig;
            raw.lflag.ICANON = false;
            raw.lflag.ECHO = false;
            // Disable signal generation: Ctrl-C arrives as byte 0x03 instead of
            // SIGINT, so the quit path in poll() handles it and deinit() always runs.
            raw.lflag.ISIG = false;
            // VMIN=0, VTIME=0 → non-blocking single-byte reads
            raw.cc[@backingInt(std.posix.V.MIN)] = 0;
            raw.cc[@backingInt(std.posix.V.TIME)] = 0;
            try std.posix.tcsetattr(t.in_fd, .FLUSH, raw);
        }
        // Restore raw mode / alt screen if anything after tcsetattr fails.
        errdefer t.deinit();
        // Arm the file-scope globals so the panic/signal handlers can restore state.
        g_orig_termios = t.orig_termios;
        g_in_fd = t.in_fd;
        g_active.store(true, .release);
        installSignalHandlers();
        try t.writeAll("\x1b[?1049h\x1b[?25l"); // alt screen + hide cursor
        return t;
    }

    pub fn deinit(self: *Tui) void {
        // Clear the panic-restore flag first so that, if writeAll somehow panics,
        // the panic handler still has a consistent view.
        g_active.store(false, .release);
        self.writeAll("\x1b[?2026l\x1b[?25h\x1b[?1049l") catch {}; // show cursor + leave alt screen
        if (self.orig_termios) |orig| {
            std.posix.tcsetattr(self.in_fd, .FLUSH, orig) catch {};
        }
        self.frame_buf.deinit(self.allocator);
    }

    fn writeAll(self: *Tui, bytes: []const u8) !void {
        return writeAllRaw(self.out_fd, bytes);
    }

    /// Non-blocking poll: wait up to timeout_ms for a keypress.
    /// Returns .quit on 'q' or Ctrl-C (0x03), else .none.
    pub fn poll(self: *Tui, timeout_ms: u64) !Key {
        var fds = [_]std.posix.pollfd{.{
            .fd = self.in_fd,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        const n = std.posix.poll(&fds, @intCast(@min(timeout_ms, @as(u64, std.math.maxInt(i32))))) catch 0;
        if (n == 0) return .none;
        var buf: [8]u8 = undefined;
        const r = std.posix.read(self.in_fd, &buf) catch return .none;
        if (r == 0) return .none;
        for (buf[0..r]) |c| {
            if (c == 'q' or c == 0x03) return .quit;
        }
        return .none;
    }

    pub fn paint(
        self: *Tui,
        graph_lines: []const line.StyledLine,
        table_lines: []const line.StyledLine,
        title: []const u8,
        status: ?[]const u8,
    ) !void {
        try formatFrame(self.allocator, &self.frame_buf, graph_lines, table_lines, title, status);
        try self.writeAll(self.frame_buf.items);
    }
};
