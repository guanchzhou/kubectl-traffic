const std = @import("std");
const tui = @import("render_tui");
const line = @import("render_line");

test "formatFrame uses synchronized output, cursor home, per-line clear, and no full-screen erase" {
    const allocator = std.testing.allocator;
    const g_spans = [_]line.Span{.{ .text = "graph-row", .color = .cyan }};
    const t_spans = [_]line.Span{.{ .text = "table-row", .color = .green }};
    const graph_lines = [_]line.StyledLine{.{ .spans = @constCast(&g_spans) }};
    const table_lines = [_]line.StyledLine{.{ .spans = @constCast(&t_spans) }};

    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(allocator);

    try tui.formatFrame(allocator, &buf, &graph_lines, &table_lines, "deploy/web\x1b[31m", "err\x1b[2J");

    try std.testing.expect(std.mem.startsWith(u8, buf.items, "\x1b[?2026h\x1b[H"));
    try std.testing.expect(std.mem.endsWith(u8, buf.items, "\x1b[J\x1b[?2026l"));
    try std.testing.expect(std.mem.indexOf(u8, buf.items, "\x1b[2J") == null);
    try std.testing.expect(std.mem.indexOf(u8, buf.items, "\x1b[K\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, buf.items, "graph-row") != null);
    try std.testing.expect(std.mem.indexOf(u8, buf.items, "table-row") != null);

    // Second frame reuses buffer without accumulating previous frame contents.
    const first_len = buf.items.len;
    try tui.formatFrame(allocator, &buf, &graph_lines, &table_lines, "deploy/web", null);
    try std.testing.expect(buf.items.len <= first_len);
    try std.testing.expect(std.mem.indexOf(u8, buf.items, "err") == null);
}

test "restoreOnPanic is safe and idempotent when inactive" {
    try std.testing.expect(!tui.isActive());
    tui.restoreOnPanic();
    tui.restoreOnPanic();
    try std.testing.expect(!tui.isActive());
}
