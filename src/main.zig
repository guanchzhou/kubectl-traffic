const std = @import("std");
const cli = @import("cli");
const bootstrap = @import("bootstrap");
const discovery = @import("discovery");
const target = @import("target");
const app = @import("app");
const tui = @import("render_tui");
const names = @import("names");

/// Custom panic handler: restore the terminal before printing the panic message
/// and stack trace, so the output is readable and the shell is not left broken.
pub const panic = std.debug.FullPanic(panicFn);

pub const std_options: std.Options = .{ .logFn = logFn };

/// Drop log output while the alternate screen is up; it would be painted over
/// the frame and then erased by the next redraw anyway.
fn logFn(
    comptime level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    if (tui.isActive()) return;
    std.log.defaultLog(level, scope, format, args);
}

fn panicFn(msg: []const u8, first_trace_addr: ?usize) noreturn {
    tui.restoreOnPanic();
    std.debug.defaultPanic(msg, first_trace_addr);
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    // toSlice uses the arena allocator; result lifetime = process arena lifetime.
    const raw = try init.minimal.args.toSlice(init.arena.allocator());

    if (raw.len < 2) {
        std.debug.print("{s}\n", .{cli.Cli.help});
        return;
    }

    // Build a []const []const u8 from the sentinel-terminated slice so cli.parse
    // receives the type it expects.
    const args_buf = try allocator.alloc([]const u8, raw.len - 1);
    defer allocator.free(args_buf);
    for (raw[1..], 0..) |a, i| args_buf[i] = a;

    const c = cli.parse(allocator, args_buf) catch |err| {
        if (err == error.HelpRequested) {
            std.debug.print("{s}\n", .{cli.Cli.help});
            return;
        }
        std.debug.print("error: {s}\n\n{s}\n", .{ @errorName(err), cli.Cli.help });
        std.process.exit(1);
    };

    var boot = if (c.server) |url|
        try bootstrap.fromServer(allocator, io, url, c.namespace orelse "default")
    else
        bootstrap.fromKubeconfig(allocator, io, c.context) catch |err| {
            const msg = bootstrap.unsupportedMessage(err) orelse return err;
            std.debug.print("error: {s}\n", .{msg});
            std.process.exit(1);
        };
    defer boot.deinit();

    const ns = c.namespace orelse boot.namespace;
    try names.validate(ns);

    const resolved_pod_workload: ?[]const u8 = switch (c.kind) {
        .deployment => null,
        .pod => try target.resolvePod(&boot.client, allocator, ns, c.name),
    };
    defer if (resolved_pod_workload) |w| allocator.free(w);
    const workload = resolved_pod_workload orelse c.name;

    const tgt = if (c.prometheus) |ref| try discovery.parseOverride(ref) else discovery.default();

    const title = try app.formatTitle(allocator, @tagName(c.kind), c.name, ns);
    defer allocator.free(title);

    if (c.once) {
        try app.runOnce(allocator, &boot.client, tgt, workload, ns, c.top, title);
    } else {
        try app.run(allocator, &boot.client, tgt, workload, ns, c.interval_ms, c.top, title);
    }
}
