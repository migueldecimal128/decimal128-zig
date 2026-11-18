//! Error-bound evidence for the boundary test (D48ZigWorkOrder.md Phase 3; Swift
//! TestD48Bounds): for every resources/d48/transc_truth.txt line (130-digit truth
//! from Python decimal, read at run time, Z-11), the
//! error of the D48 value, in units of its last digit, must stay under the bound
//! the boundary test assumes, each per-function count must equal the Zig
//! prototype's and each maximum must be at or below it. Prints the largest
//! error seen per function.

const std = @import("std");
const d = @import("../core/d128.zig");
const D128 = d.D128;
const d48mod = @import("../core/d48.zig");
const D48 = d48mod.D48;
const expd48 = @import("../core/d128_exp_d48.zig");
const logd48 = @import("../core/d128_log_d48.zig");
const d48round = @import("../core/d48_round_to_integral.zig");
const u320m = @import("../primitive/u320.zig");
const U320 = u320m.U320;
const mulm = @import("../primitive/u320_mul.zig");
const parseD128 = @import("../core/d128_parse.zig");

const TRUTH_PATH = "resources/d48/transc_truth.txt";
const INT64_MIN: i64 = std.math.minInt(i64);

const Big = struct { neg: bool, c: u1024, q: i64 };

fn parseBig(tok: []const u8) Big {
    const neg = tok[0] == '-';
    const body = if (neg) tok[1..] else tok;
    const e = std.mem.indexOfScalar(u8, body, 'E').?;
    return .{ .neg = neg, .c = std.fmt.parseInt(u1024, body[0..e], 10) catch unreachable, .q = std.fmt.parseInt(i64, body[e + 1 ..], 10) catch unreachable };
}

fn toD128(b: Big) D128 {
    var buf: [64]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{s}{d}E{d}", .{ if (b.neg) "-" else "", b.c, b.q }) catch unreachable;
    var out: D128 = undefined;
    std.debug.assert(parseD128.d128_parse(s, &out));
    return out;
}

fn p10(k: i64) u1024 {
    return std.math.pow(u1024, 10, @intCast(k));
}

/// |R − truth| in units of R's last digit (rounded up), R = coeff·10^qExp.
fn unitsOff(neg: bool, coeff: u320, qExp: i64, t: Big) u1024 {
    if (neg != t.neg) return std.math.maxInt(u1024);
    const m = @min(qExp, t.q);
    if ((qExp - m > 250) or (t.q - m > 250)) return std.math.maxInt(u1024);
    const a = @as(u1024, coeff) * p10(qExp - m);
    const b = t.c * p10(t.q - m);
    const diff = if (a > b) a - b else b - a;
    const unit = p10(qExp - m);
    return (diff + unit - 1) / unit;
}

const Stat = struct {
    name: []const u8,
    n: usize = 0,
    maxD48: u1024 = 0,
    overD48: usize = 0,

    fn add(self: *Stat, d48Err: u1024, d48Bound: U320) void {
        self.n += 1;
        self.maxD48 = @max(self.maxD48, d48Err);
        if (d48Err > d48Bound.v) self.overD48 += 1;
    }
};

test "kernelErrorsAtOrBelowZigMaxima" {
    var stats = [_]Stat{ .{ .name = "exp" }, .{ .name = "exp10" }, .{ .name = "ln" }, .{ .name = "log10" }, .{ .name = "pow" } };
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    const io = threaded.io();
    const text = std.Io.Dir.cwd().readFileAlloc(io, TRUTH_PATH, a, .limited(4 * 1024 * 1024)) catch |e| std.debug.panic("cannot read {s}: {s}", .{ TRUTH_PATH, @errorName(e) });
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if ((line.len == 0) or (line[0] == '#')) continue;
        var it = std.mem.tokenizeScalar(u8, line, ' ');
        const fnName = it.next().?;
        const x = toD128(parseBig(it.next().?));
        var tok = it.next().?;
        var y: D128 = undefined;
        if (!std.mem.eql(u8, tok, "->")) {
            y = toD128(parseBig(tok));
            tok = it.next().?;
        }
        const truth = parseBig(it.next().?);
        const x48 = logd48.d48_fromD128(x, d.d128_signFlag(x));

        if (std.mem.eql(u8, fnName, "exp")) {
            if (d.d128_sciExp(x) >= 6) continue;
            const s = expd48.expScaled_d48(x);
            stats[0].add(unitsOff(false, d48mod.d48_u320(s.z).v, d48mod.d48_qExp(s.z) + s.n, truth), expd48.E_EXP_D48);
        } else if (std.mem.eql(u8, fnName, "exp10")) {
            if (d48round.d48_toLongOrMin(x48) != INT64_MIN) continue; // exact integer power
            const s = expd48.exp10Scaled_d48(x48);
            stats[1].add(unitsOff(false, d48mod.d48_u320(s.z).v, d48mod.d48_qExp(s.z) + s.n, truth), expd48.E_EXP_D48);
        } else if (std.mem.eql(u8, fnName, "ln") or std.mem.eql(u8, fnName, "log10")) {
            const isLog10 = fnName.len == 5;
            const r = logd48.d48_logMagnitude(x48, isLog10);
            const k: usize = if (isLog10) 3 else 2;
            stats[k].add(unitsOff(d48mod.d48_signFlag(r), d48mod.d48_u320(r).v, d48mod.d48_qExp(r), truth), logd48.E_LOG_D48);
        } else {
            const u = d48mod.d48_multiply(logd48.d48_fromD128(y, d.d128_signFlag(y)), logd48.d48_logMagnitude(x48, true));
            if (d48round.d48_toLongOrMin(u) != INT64_MIN) continue;
            const s = expd48.exp10Scaled_d48(u);
            const uMag = mulm.mulPow10_320(U320.fromDw0(1000), @max(0, d48mod.d48_sciExp(u) + 1));
            stats[4].add(unitsOff(false, d48mod.d48_u320(s.z).v, d48mod.d48_qExp(s.z) + s.n, truth), u320m.add_320_320x320(expd48.E_EXP_D48, uMag));
        }
    }
    var over: usize = 0;
    for (stats) |st| {
        std.debug.print("BOUNDS {s:6} n={d:4}  D48 max {d} units  over {d}\n", .{ st.name, st.n, st.maxD48, st.overD48 });
        over += st.overD48;
    }
    try std.testing.expectEqual(@as(usize, 0), over);
    // The maxima and counts every port reproduces (Swift / C / Rust).
    const want = [_]struct { n: usize, max: u1024 }{ .{ .n = 400, .max = 42 }, .{ .n = 378, .max = 41 }, .{ .n = 400, .max = 93 }, .{ .n = 400, .max = 42 }, .{ .n = 400, .max = 3764 } };
    for (stats, want) |st, w| {
        try std.testing.expectEqual(w.n, st.n);
        try std.testing.expect(st.maxD48 <= w.max);
    }
}
