const std = @import("std");
const model = @import("model");
const graph = @import("render_graph");

test "graph shows target, top inbound peer with rate, and totals" {
    var m = model.TrafficModel.init(std.testing.allocator, 8);
    defer m.deinit();
    try m.setRate(.inbound, "istio-ingressgw", "istio-system", 12.4);
    try m.setRate(.outbound, "baz", "demo", 5.0);

    const lines = try graph.render(std.testing.allocator, &m, "foo", "demo", 6);
    defer graph.freeLines(std.testing.allocator, lines);

    var joined = std.ArrayList(u8).empty;
    defer joined.deinit(std.testing.allocator);
    for (lines) |ln| {
        const t = try ln.plainText(std.testing.allocator);
        defer std.testing.allocator.free(t);
        try joined.appendSlice(std.testing.allocator, t);
        try joined.append(std.testing.allocator, '\n');
    }
    const all = joined.items;
    try std.testing.expect(std.mem.indexOf(u8, all, "foo") != null);
    try std.testing.expect(std.mem.indexOf(u8, all, "istio-ingressgw") != null);
    try std.testing.expect(std.mem.indexOf(u8, all, "12.4") != null);
    try std.testing.expect(std.mem.indexOf(u8, all, "baz") != null);
    try std.testing.expect(std.mem.indexOf(u8, all, "in") != null);
}

test "graph truncates multibyte UTF-8 peer names on codepoint boundaries and handles huge rates" {
    // 40 two-byte/three-byte codepoints (> NAME_CAP = 34): naive byte slicing at 34 would split UTF-8.
    const long_utf8_in = "αβγδεζηθικλμνξοπρστυφχψωαβγδεζηθικλμνξοπ";
    const long_utf8_out = "日本語テストサービス名前がとても長いワークロード日本語テストサービス名前";

    const trunc_in = graph.truncateUtf8(long_utf8_in, 34);
    try std.testing.expectEqual(@as(usize, 34), trunc_in.cols);
    try std.testing.expect(std.unicode.utf8ValidateSlice(trunc_in.slice));

    const trunc_out = graph.truncateUtf8(long_utf8_out, 34);
    try std.testing.expectEqual(@as(usize, 34), trunc_out.cols);
    try std.testing.expect(std.unicode.utf8ValidateSlice(trunc_out.slice));

    var m = model.TrafficModel.init(std.testing.allocator, 8);
    defer m.deinit();
    try m.setRate(.inbound, long_utf8_in, "demo", 2_500_000_000.0);
    try m.setRate(.outbound, long_utf8_out, "demo", 1_200_000.0);

    const lines = try graph.render(std.testing.allocator, &m, "target-svc", "demo", 6);
    defer graph.freeLines(std.testing.allocator, lines);

    for (lines) |ln| {
        const t = try ln.plainText(std.testing.allocator);
        defer std.testing.allocator.free(t);
        try std.testing.expect(std.unicode.utf8ValidateSlice(t));
    }
}
