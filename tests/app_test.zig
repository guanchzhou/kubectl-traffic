const std = @import("std");
const app = @import("app");
const model = @import("model");
const prom = @import("prom_client");

test "applyRate folds inbound samples into model keyed by source_workload" {
    const json =
        \\{"status":"success","data":{"resultType":"vector","result":[
        \\{"metric":{"source_workload":"bar","source_workload_namespace":"demo"},"value":[1,"3.5"]}
        \\]}}
    ;
    var v = try prom.parseVector(std.testing.allocator, json);
    defer v.deinit();
    var m = model.TrafficModel.init(std.testing.allocator, 8);
    defer m.deinit();
    try app.applyRate(&m, .inbound, &v, model.TrafficModel.setRate);
    try std.testing.expectApproxEqAbs(@as(f64, 3.5), m.peer(.inbound, "bar").?.req_per_s, 1e-9);
}

test "applyRate folds outbound samples keyed by destination_workload" {
    const json =
        \\{"status":"success","data":{"resultType":"vector","result":[
        \\{"metric":{"destination_workload":"baz","destination_workload_namespace":"demo"},"value":[1,"5"]}
        \\]}}
    ;
    var v = try prom.parseVector(std.testing.allocator, json);
    defer v.deinit();
    var m = model.TrafficModel.init(std.testing.allocator, 8);
    defer m.deinit();
    try app.applyRate(&m, .outbound, &v, model.TrafficModel.setRate);
    try std.testing.expectApproxEqAbs(@as(f64, 5), m.peer(.outbound, "baz").?.req_per_s, 1e-9);
}

test "applyRateWithErrors sums series and counts 5xx as errors" {
    const json =
        \\{"status":"success","data":{"resultType":"vector","result":[
        \\{"metric":{"source_workload":"bar","source_workload_namespace":"demo"},"value":[1,"9"]},
        \\{"metric":{"source_workload":"bar","source_workload_namespace":"demo","kt_class":"5"},"value":[1,"1"]},
        \\{"metric":{"source_workload":"qux","source_workload_namespace":"demo"},"value":[1,"NaN"]}
        \\]}}
    ;
    var v = try prom.parseVector(std.testing.allocator, json);
    defer v.deinit();
    var m = model.TrafficModel.init(std.testing.allocator, 8);
    defer m.deinit();
    m.beginTick();
    try app.applyRateWithErrors(&m, .inbound, &v);
    const p = m.peer(.inbound, "bar").?;
    try std.testing.expectApproxEqAbs(@as(f64, 10), p.req_per_s, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1), p.err_per_s, 1e-9);
    try std.testing.expect(m.peer(.inbound, "qux") == null);
}

test "applyLatency joins p50/p99 in O(N+M), handles p99-only peers, and filters non-finite values" {
    const json50 =
        \\{"status":"success","data":{"resultType":"vector","result":[
        \\{"metric":{"source_workload":"both","source_workload_namespace":"demo"},"value":[1,"12.5"]},
        \\{"metric":{"source_workload":"only50","source_workload_namespace":"demo"},"value":[1,"7.0"]},
        \\{"metric":{"source_workload":"bad","source_workload_namespace":"demo"},"value":[1,"NaN"]}
        \\]}}
    ;
    const json99 =
        \\{"status":"success","data":{"resultType":"vector","result":[
        \\{"metric":{"source_workload":"both","source_workload_namespace":"demo"},"value":[1,"88.0"]},
        \\{"metric":{"source_workload":"only99","source_workload_namespace":"demo"},"value":[1,"140.0"]},
        \\{"metric":{"source_workload":"bad","source_workload_namespace":"demo"},"value":[1,"+Inf"]}
        \\]}}
    ;
    var v50 = try prom.parseVector(std.testing.allocator, json50);
    defer v50.deinit();
    var v99 = try prom.parseVector(std.testing.allocator, json99);
    defer v99.deinit();

    var m = model.TrafficModel.init(std.testing.allocator, 8);
    defer m.deinit();

    try app.applyLatency(&m, .inbound, &v50, &v99);

    const both = m.peer(.inbound, "both").?;
    try std.testing.expectApproxEqAbs(@as(f64, 12.5), both.p50_ms, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 88.0), both.p99_ms, 1e-9);

    const only50 = m.peer(.inbound, "only50").?;
    try std.testing.expectApproxEqAbs(@as(f64, 7.0), only50.p50_ms, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), only50.p99_ms, 1e-9);

    const only99 = m.peer(.inbound, "only99").?;
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), only99.p50_ms, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 140.0), only99.p99_ms, 1e-9);

    try std.testing.expect(m.peer(.inbound, "bad") == null);
}

test "waitForNextTick throttles rapid non-quit keypresses until interval elapses and exits immediately on quit" {
    const tui_mod = @import("render_tui");
    const FakeClock = struct {
        var t: u64 = 0;
        fn now() u64 {
            return t;
        }
    };

    // Case 1: 5 rapid non-quit keypresses (each advancing 100ms) must wait full 1000ms interval.
    {
        const FakePoller = struct {
            calls: usize = 0,
            last_timeout: u64 = 0,
            pub fn poll(self: *@This(), timeout_ms: u64) !tui_mod.Key {
                self.calls += 1;
                self.last_timeout = timeout_ms;
                if (self.calls <= 5) {
                    FakeClock.t += 100;
                    return .none;
                }
                FakeClock.t += timeout_ms;
                return .none;
            }
        };
        FakeClock.t = 10_000;
        var poller: FakePoller = .{};
        const key = try app.waitForNextTick(&poller, 1_000, FakeClock.now);
        try std.testing.expectEqual(tui_mod.Key.none, key);
        try std.testing.expectEqual(@as(usize, 6), poller.calls);
        try std.testing.expectEqual(@as(u64, 11_000), FakeClock.t);
    }

    // Case 2: quit key returns immediately without waiting out remaining interval.
    {
        const QuitPoller = struct {
            calls: usize = 0,
            pub fn poll(self: *@This(), _: u64) !tui_mod.Key {
                self.calls += 1;
                FakeClock.t += 10;
                return .quit;
            }
        };
        FakeClock.t = 20_000;
        var poller: QuitPoller = .{};
        const key = try app.waitForNextTick(&poller, 5_000, FakeClock.now);
        try std.testing.expectEqual(tui_mod.Key.quit, key);
        try std.testing.expectEqual(@as(usize, 1), poller.calls);
        try std.testing.expectEqual(@as(u64, 20_010), FakeClock.t);
    }
}
