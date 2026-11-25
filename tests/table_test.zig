const std = @import("std");
const model = @import("model");
const table = @import("render_table");

test "table renders a header + a peer row per direction" {
    var m = model.TrafficModel.init(std.testing.allocator, 8);
    defer m.deinit();
    try m.setRate(.inbound, "bar", "demo", 3.1);
    try m.setLatency(.inbound, "bar", "demo", 4, 11);
    m.commitTick();

    const lines = try table.render(std.testing.allocator, &m);
    defer table.freeLines(std.testing.allocator, lines);

    var found = false;
    for (lines) |ln| {
        const txt = try ln.plainText(std.testing.allocator);
        defer std.testing.allocator.free(txt);
        if (std.mem.indexOf(u8, txt, "bar") != null and std.mem.indexOf(u8, txt, "3.1") != null) found = true;
    }
    try std.testing.expect(found);
}

test "table.render does not leak on OOM in header or peerRow" {
    var m = model.TrafficModel.init(std.testing.allocator, 8);
    defer m.deinit();
    try m.setRate(.inbound, "svc-a", "demo", 12.5);
    try m.setLatency(.inbound, "svc-a", "demo", 3, 25);
    try m.setRate(.outbound, "svc-b", "demo", 2_500_000_000.0);
    try m.setLatency(.outbound, "svc-b", "demo", 10, 3_000_000.0);
    m.commitTick();

    const run = struct {
        fn f(alloc: std.mem.Allocator, mdl: *model.TrafficModel) !void {
            const lines = try table.render(alloc, mdl);
            table.freeLines(alloc, lines);
        }
    }.f;

    try std.testing.checkAllAllocationFailures(std.testing.allocator, run, .{&m});
}
