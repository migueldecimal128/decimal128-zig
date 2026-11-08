//! Transcendental microbenchmark (D48ZigPrototypeWorkOrder.md Phase 6): ns/op for
//! exp / exp10 / ln / log10 / pow / pown (n > 0 and n < 0) on a pool of 64 inputs
//! per op taken from widesweep_inputs.txt, ties-to-even. Build once per domain:
//!   zig build transcendental -Doptimize=ReleaseFast -Dwide=d38
//!   zig build transcendental -Doptimize=ReleaseFast -Dwide=d48
//! Each measurement cycles the whole pool (so branch history is realistic), takes
//! ~30 ms, and reports the min over reps.

const std = @import("std");
const dec = @import("decimal128");
const D = dec.Decimal128;
const Rounding = dec.Rounding;

const INPUTS = @embedFile("widesweep_inputs.txt");
const POOL = 64;
const reps = 7;

const Op = enum { exp, exp10, ln, log10, pow, pown_pos, pown_neg };

const Arg = struct { x: D, y: D, n: i64 };

fn nowNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

fn source(op: Op) []const u8 {
    return switch (op) {
        .exp => "exp",
        .exp10 => "exp10",
        .ln => "ln",
        .log10 => "log10",
        .pow => "pow",
        .pown_pos, .pown_neg => "pown",
    };
}

fn loadPool(op: Op, pool: *[POOL]Arg) void {
    var lines = std.mem.splitScalar(u8, INPUTS, '\n');
    var count: usize = 0;
    while (lines.next()) |line| {
        if (count == POOL) break;
        var it = std.mem.tokenizeScalar(u8, line, ' ');
        const name = it.next() orelse continue;
        if (!std.mem.eql(u8, name, source(op))) continue;
        _ = it.next(); // mode: the bench always uses ties-to-even
        const x = D.parse(it.next().?).?;
        var a = Arg{ .x = x, .y = x, .n = 0 };
        if (it.next()) |arg| {
            if (op == .pow) {
                a.y = D.parse(arg).?;
            } else {
                const n = std.fmt.parseInt(i64, arg, 10) catch unreachable;
                a.n = if (op == .pown_neg) -n else n;
            }
        }
        pool[count] = a;
        count += 1;
    }
    std.debug.assert(count == POOL);
}

inline fn apply(op: Op, a: Arg) D {
    const r = Rounding.tiesToEven;
    return switch (op) {
        .exp => r.exp(a.x),
        .exp10 => r.exp10(a.x),
        .ln => r.ln(a.x),
        .log10 => r.log10(a.x),
        .pow => r.raisedTo(a.x, a.y),
        .pown_pos, .pown_neg => r.raisedToInt(a.x, a.n),
    };
}

fn pass(op: Op, pool: *[POOL]Arg, passes: u64) u64 {
    var sink: D = pool[0].x;
    const t0 = nowNs();
    var p: u64 = 0;
    while (p < passes) : (p += 1) {
        for (pool) |*a| {
            std.mem.doNotOptimizeAway(a);
            sink = apply(op, a.*);
            std.mem.doNotOptimizeAway(&sink);
        }
    }
    return nowNs() - t0;
}

fn ns(op: Op) f64 {
    var pool: [POOL]Arg = undefined;
    loadPool(op, &pool);
    var passes: u64 = 1;
    while (pass(op, &pool, passes) < 2_000_000) passes *= 2;
    const per_pass = @as(f64, @floatFromInt(pass(op, &pool, passes))) / @as(f64, @floatFromInt(passes));
    const target: u64 = @max(1, @as(u64, @intFromFloat(30_000_000.0 / per_pass)));
    var best: f64 = std.math.floatMax(f64);
    var r: usize = 0;
    while (r < reps) : (r += 1) {
        const dt = pass(op, &pool, target);
        const v = @as(f64, @floatFromInt(dt)) / @as(f64, @floatFromInt(target * POOL));
        best = @min(best, v);
    }
    return best;
}

pub fn main() void {
    std.debug.print("op        ns/op\n", .{});
    inline for (@typeInfo(Op).@"enum".fields) |f| {
        std.debug.print("{s:9} {d:8.1}\n", .{ f.name, ns(@enumFromInt(f.value)) });
    }
}
