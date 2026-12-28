// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Transcendental microbenchmark (D48ZigWorkOrder.md Z-12): ns/op for exp / exp10 /
//! log / log10 / pow / pown (n > 0 and n < 0) / compound (CompoundD48OnePlusXWorkOrder.md) /
//! logp1 / log2p1 / log10p1 / expm1 / exp10m1 (LogP1ExpM1WorkOrder.md)
//! on the transcendental benchmark pools (resources/d48/bench_pool.txt, named for the
//! D48 work that created them; 64 inputs per op, the same inputs every port measures),
//! ties-to-even:
//!   zig build transcendental -Doptimize=ReleaseFast
//! Each measurement cycles the whole pool (so branch history is realistic), takes
//! ~30 ms, and reports the min over reps.

const std = @import("std");
const dec = @import("decimal128");
const D = dec.Decimal128;
const Rounding = dec.Rounding;

const POOL_PATH = "resources/d48/bench_pool.txt";
const POOL = 64;
const reps = 7;

const Op = enum { exp, exp10, log, log10, pow, pown_pos, pown_neg, compound, logp1, log2p1, log10p1, expm1, exp10m1 };

const Arg = struct { x: D, y: D, n: i64 };

fn nowNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

/// The op's 64 lines from bench_pool.txt: `op x [y|n]` (pown_neg's n is negative).
fn loadPool(text: []const u8, op: Op, pool: *[POOL]Arg) void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var count: usize = 0;
    while (lines.next()) |line| {
        if ((line.len == 0) or (line[0] == '#')) continue;
        var it = std.mem.tokenizeAny(u8, line, " \r");
        const name = it.next() orelse continue;
        if (!std.mem.eql(u8, name, @tagName(op))) continue;
        if (count == POOL) @panic("bench_pool.txt: more than 64 lines for an op");
        const x = D.parse(it.next().?).?;
        var a = Arg{ .x = x, .y = x, .n = 0 };
        if (it.next()) |arg| {
            if (op == .pow) {
                a.y = D.parse(arg).?;
            } else {
                a.n = std.fmt.parseInt(i64, arg, 10) catch unreachable;
            }
        }
        pool[count] = a;
        count += 1;
    }
    if (count != POOL) @panic("bench_pool.txt: fewer than 64 lines for an op");
}

inline fn apply(op: Op, a: Arg) D {
    const r = Rounding.tiesToEven;
    return switch (op) {
        .exp => r.exp(a.x),
        .exp10 => r.exp10(a.x),
        .log => r.log(a.x),
        .log10 => r.log10(a.x),
        .pow => r.pow(a.x, a.y),
        .pown_pos, .pown_neg => r.pown(a.x, a.n),
        .compound => r.compound(a.x, a.n),
        .logp1 => r.logp1(a.x),
        .log2p1 => r.log2p1(a.x),
        .log10p1 => r.log10p1(a.x),
        .expm1 => r.expm1(a.x),
        .exp10m1 => r.exp10m1(a.x),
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

fn ns(text: []const u8, op: Op) f64 {
    var pool: [POOL]Arg = undefined;
    loadPool(text, op, &pool);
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

pub fn main(init: std.process.Init) !void {
    const text = try std.Io.Dir.cwd().readFileAlloc(init.io, POOL_PATH, init.arena.allocator(), .limited(1024 * 1024));
    std.debug.print("op        ns/op\n", .{});
    inline for (@typeInfo(Op).@"enum".fields) |f| {
        std.debug.print("{s:9} {d:8.1}\n", .{ f.name, ns(text, @enumFromInt(f.value)) });
    }
}
