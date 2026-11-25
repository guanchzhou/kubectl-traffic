const std = @import("std");

pub const Health = enum { good, warn, bad };

pub fn health(success_pct: f64) Health {
    if (!std.math.isFinite(success_pct)) return .bad;
    if (success_pct >= 99.9) return .good;
    if (success_pct >= 95.0) return .warn;
    return .bad;
}

pub fn rate(buf: []u8, v: f64) ![]u8 {
    if (!std.math.isFinite(v)) return std.fmt.bufPrint(buf, "-", .{});
    const a = @abs(v);
    if (a >= 1e15) return std.fmt.bufPrint(buf, "{e:.1}", .{v});
    if (a >= 1e12) return std.fmt.bufPrint(buf, "{d:.1}T", .{v / 1e12});
    if (a >= 1e9) return std.fmt.bufPrint(buf, "{d:.1}G", .{v / 1e9});
    if (a >= 1e6) return std.fmt.bufPrint(buf, "{d:.1}M", .{v / 1e6});
    return std.fmt.bufPrint(buf, "{d:.1}", .{v});
}

pub fn percent(buf: []u8, v: f64) ![]u8 {
    if (!std.math.isFinite(v)) return std.fmt.bufPrint(buf, "-", .{});
    if (@abs(v) >= 1e6) return std.fmt.bufPrint(buf, "{e:.1}%", .{v});
    return std.fmt.bufPrint(buf, "{d:.1}%", .{v});
}

pub fn latencyMs(buf: []u8, ms: f64) ![]u8 {
    if (!std.math.isFinite(ms)) return std.fmt.bufPrint(buf, "-", .{});
    const a = @abs(ms);
    if (a >= 1e15) return std.fmt.bufPrint(buf, "{e:.1}ms", .{ms});
    if (a >= 1e12) return std.fmt.bufPrint(buf, "{d:.1}Tms", .{ms / 1e12});
    if (a >= 1e9) return std.fmt.bufPrint(buf, "{d:.1}Gms", .{ms / 1e9});
    if (a >= 1e6) return std.fmt.bufPrint(buf, "{d:.1}Mms", .{ms / 1e6});
    return std.fmt.bufPrint(buf, "{d:.0}ms", .{ms});
}
