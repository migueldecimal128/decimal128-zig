// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Comparison microbenchmark for the Zig port (BenchmarkMatrix.md taxonomy).
//
// decimal128-zig across the add/sub alignment bands (§3.1 — SQ/NQ/OQ/FQ) plus
// mul/div (incl. the CD / PT / PT1 divisor encodings). Zig has no idiomatic
// same-language decimal128 peer (like Go and Kotlin), so this is a fixed-input
// cross-port baseline measured against the C reference in BenchmarkResults.md —
// no in-process alternative.
//
// Methodology matches the Go/Rust/Swift harnesses: the SAME fixed representative
// operands per band (best-case, branch-predicted), so the ns/op are comparable
// cross-port. Folding/LICM is defeated by routing one operand through
// std.mem.doNotOptimizeAway each iteration and consuming the result into a sink.
// Iteration count is adaptive (calibrate, then target ~30 ms/measurement); the
// headline is the min over reps (throughput, thru*). Operators map to the
// flag-free `_tte` rung (the public Decimal128 add/subtract/multiply/divide).
//
// Run: zig build bench -Doptimize=ReleaseFast

const std = @import("std");
const decimal128 = @import("decimal128");
const D = decimal128.Decimal128;

const reps = 7;

fn nowNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

fn parse(s: []const u8) D {
    return D.parse(s) orelse std.debug.panic("decimal128 parse failed: {s}", .{s});
}

const Op = enum { add, sub, mul, div };

inline fn apply(op: Op, a: D, b: D) D {
    return switch (op) {
        .add => a.add(b),
        .sub => a.subtract(b),
        .mul => a.multiply(b),
        .div => a.divide(b),
    };
}

// ns/op of `op` on fixed operands; one doNotOptimizeAway(a) per iter defeats
// folding/LICM. Adaptive iteration count (~30 ms/measurement); min over reps.
fn ns(op: Op, a: D, b: D) f64 {
    var sink: D = a;

    // calibrate: grow until a measured pass exceeds ~2 ms.
    var calib: u64 = 1024;
    var per_op: f64 = 1.0;
    while (calib <= 100_000_000) : (calib *= 8) {
        var av = a;
        const t0 = nowNs();
        var i: u64 = 0;
        while (i < calib) : (i += 1) {
            std.mem.doNotOptimizeAway(&av);
            sink = apply(op, av, b);
        }
        const dt = nowNs() - t0;
        std.mem.doNotOptimizeAway(&sink);
        if (dt > 2_000_000) {
            per_op = @as(f64, @floatFromInt(dt)) / @as(f64, @floatFromInt(calib));
            break;
        }
    }

    const iters: u64 = @max(10_000, @as(u64, @intFromFloat(30_000_000.0 / @max(per_op, 0.05))));
    var best: f64 = std.math.floatMax(f64);
    var r: usize = 0;
    while (r < reps) : (r += 1) {
        var av = a;
        const t0 = nowNs();
        var i: u64 = 0;
        while (i < iters) : (i += 1) {
            std.mem.doNotOptimizeAway(&av);
            sink = apply(op, av, b);
        }
        const dt = nowNs() - t0;
        std.mem.doNotOptimizeAway(&sink);
        const v = @as(f64, @floatFromInt(dt)) / @as(f64, @floatFromInt(iters));
        if (v < best) best = v;
    }
    return best;
}

// ns/op of the ternary FMA `s.addingProduct(l, r)` (self=addend); mirrors `ns`
// exactly (adaptive ~30 ms, min over reps) but black-boxes the addend each iter.
fn nsFma(s: D, l: D, r: D) f64 {
    var sink: D = s;

    // calibrate: grow until a measured pass exceeds ~2 ms.
    var calib: u64 = 1024;
    var per_op: f64 = 1.0;
    while (calib <= 100_000_000) : (calib *= 8) {
        var sv = s;
        const t0 = nowNs();
        var i: u64 = 0;
        while (i < calib) : (i += 1) {
            std.mem.doNotOptimizeAway(&sv);
            sink = sv.addingProduct(l, r);
        }
        const dt = nowNs() - t0;
        std.mem.doNotOptimizeAway(&sink);
        if (dt > 2_000_000) {
            per_op = @as(f64, @floatFromInt(dt)) / @as(f64, @floatFromInt(calib));
            break;
        }
    }

    const iters: u64 = @max(10_000, @as(u64, @intFromFloat(30_000_000.0 / @max(per_op, 0.05))));
    var best: f64 = std.math.floatMax(f64);
    var r_i: usize = 0;
    while (r_i < reps) : (r_i += 1) {
        var sv = s;
        const t0 = nowNs();
        var i: u64 = 0;
        while (i < iters) : (i += 1) {
            std.mem.doNotOptimizeAway(&sv);
            sink = sv.addingProduct(l, r);
        }
        const dt = nowNs() - t0;
        std.mem.doNotOptimizeAway(&sink);
        const v = @as(f64, @floatFromInt(dt)) / @as(f64, @floatFromInt(iters));
        if (v < best) best = v;
    }
    return best;
}

const Case = struct { label: []const u8, a: []const u8, b: []const u8, op: Op };

// Fixed operands per band — the SAME literals as the Go/Rust/Swift harnesses.
const A34 = "12345.67890123456789012345678901234";
const B34 = "98765.43210987654321098765432109876";

const cases = [_]Case{
    .{ .label = "add  SQ  ", .a = "123456.789", .b = "987654.321", .op = .add },
    .{ .label = "sub  SQ  ", .a = "123456.789", .b = "987654.321", .op = .sub },
    .{ .label = "add  NQ  ", .a = "12345.678", .b = "9876.54321", .op = .add },
    .{ .label = "sub  NQ  ", .a = "12345.678", .b = "9876.54321", .op = .sub },
    .{ .label = "add  OQ  ", .a = "1234567890123456789012345678901234", .b = "9876543210987654321098765432109876E-4", .op = .add },
    .{ .label = "sub  OQ  ", .a = "1234567890123456789012345678901234", .b = "9876543210987654321098765432109876E-4", .op = .sub },
    .{ .label = "add  FQ  ", .a = "1.23456789E+30", .b = "9.87654321E-30", .op = .add },
    .{ .label = "sub  FQ  ", .a = "1.23456789E+30", .b = "9.87654321E-30", .op = .sub },
    .{ .label = "mul  34  ", .a = A34, .b = B34, .op = .mul },
    .{ .label = "div  34  ", .a = A34, .b = B34, .op = .div },
    // PT measurement: non-PT small divisor vs power-of-ten divisor (two encodings).
    .{ .label = "div  CD  ", .a = A34, .b = "98.76", .op = .div }, // non-PT general small divisor
    .{ .label = "div  PT  ", .a = A34, .b = "1000", .op = .div }, // power of ten, Cy=1000 (m=3 + strip)
    .{ .label = "div  PT1 ", .a = A34, .b = "1E3", .op = .div }, // power of ten, Cy=1 (m=0, trivial)
};

pub fn main() void {
    const stdout = std.debug.print;
    stdout("== decimal128-zig standalone (ns/op, _tte path; fixed operands, min over reps) ==\n", .{});
    stdout("op   band     ns/op\n", .{});
    for (cases) |c| {
        const a = parse(c.a);
        const b = parse(c.b);
        const v = ns(c.op, a, b);
        stdout("{s}  {d:6.2}\n", .{ c.label, v });
    }

    // Ternary FMA sweep: self = addend, product = lhs*rhs (self.addingProduct(lhs,rhs)).
    const fma_gen = nsFma(parse("2.5"), parse(A34), parse(B34));
    stdout("{s}  {d:6.2}\n", .{ "fma gen  ", fma_gen });
    const fma_wide = nsFma(parse("1E20"), parse(A34), parse(B34));
    stdout("{s}  {d:6.2}\n", .{ "fma wide ", fma_wide });
    const fma_near = nsFma(parse(A34), parse("12345.678"), parse("9876.54321"));
    stdout("{s}  {d:6.2}\n", .{ "fma near ", fma_near });
}
