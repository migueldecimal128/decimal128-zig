// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Validates `divPow10_q128res_128_recipmul` (the single-multiply reciprocal
// kernel for `U128 / 10^pow10`, `pow10 ∈ 1…38`) against an independent `u128`
// divide/mod reference. The reference is the definition of the result, so any
// disagreement is a kernel (or M/S table) defect. The random sweep is the real
// exercise of the table: large dividends are the worst case for reciprocal
// exactness.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const r = @import("../primitive/residue.zig");
const divPow10_q128res_128_recipmul = @import("../primitive/div_pow10_recipmul128.zig").divPow10_q128res_128_recipmul;

// MARK: - Reference

/// The defining result: floor quotient plus the residue of the discarded
/// remainder relative to half an ulp. Uses only exact u128 arithmetic — no
/// overflow, since for k≥1 the divisor is even so `tenK/2` is exact and
/// `r < tenK < 2^127`.
fn reference(x: u128, k: i64) struct { q: u128, residue: r.Residue } {
    const ten_k: u128 = @intCast(s.ten(k));
    const q = x / ten_k;
    const rem = x % ten_k;
    if (rem == 0) return .{ .q = q, .residue = r.RESIDUE_EXACT };
    const half = ten_k >> 1; // exact: tenK is even for k ≥ 1
    if (rem < half) return .{ .q = q, .residue = r.RESIDUE_LT_HALF };
    if (rem == half) return .{ .q = q, .residue = r.RESIDUE_HALF };
    return .{ .q = q, .residue = r.RESIDUE_GT_HALF };
}

fn check(x: u128, k: i64) !void {
    const exp = reference(x, k);
    const got = divPow10_q128res_128_recipmul(@bitCast(@as(u64, @truncate(x))), @bitCast(@as(u64, @truncate(x >> 64))), k);
    t.expectEqual(@as(s.BI, exp.q), s.big128(got.quotDw0, got.quotDw1)) catch |e| {
        std.debug.print("quotient mismatch x={d} k={d}\n", .{ x, k });
        return e;
    };
    t.expectEqual(exp.residue, got.residue) catch |e| {
        std.debug.print("residue mismatch x={d} k={d}: got {s}, want {s}\n", .{ x, k, r.residueName(got.residue), r.residueName(exp.residue) });
        return e;
    };
}

// MARK: - Explicit edge vectors

test "explicitEdges" {
    // Each residue class at k=1, plus k=0-adjacent magnitudes.
    try check(0, 1); // zero
    try check(100, 2); // exact_100/100
    try check(102, 2); // ltHalf_102/100
    try check(150, 2); // half_150/100
    try check(107, 2); // gtHalf_107/100
    try check(std.math.maxInt(u64), 1); // u64max
    try check(std.math.maxInt(u128), 1); // u128max/10
    try check(std.math.maxInt(u128), 38); // u128max/1e38
    // Quotient that just spills past 64 bits.
    try check(@as(u128, 1) << 70, 3); // 2^70/1000
}

// MARK: - Per-k boundary vectors

// Around each residue boundary `m·10^k + {0, 1, half-1, half, half+1, tenK-1}`,
// for several multipliers `m` including the largest that keeps x ≤ U128.max.
test "boundariesAllK" {
    var k: i64 = 1;
    while (k <= 38) : (k += 1) {
        const ten_k: u128 = @intCast(s.ten(k));
        const half = ten_k >> 1;
        const max_m = (std.math.maxInt(u128) - (ten_k - 1)) / ten_k;
        const ms = [_]u128{ 0, 1, 2, 3, max_m / 2, max_m -% 1, max_m };
        for (ms) |m| {
            const base = m *% ten_k; // base + (tenK-1) ≤ U128.max by maxM construction
            try check(base, k);
            try check(base +% 1, k);
            try check(base +% (half -% 1), k);
            try check(base +% half, k);
            try check(base +% (half +% 1), k);
            try check(base +% (ten_k -% 1), k);
        }
    }
}

// MARK: - Deterministic random sweep

test "randomSweepAllK" {
    var rng = s.SplitMix64{ .state = 0x1234_5678_9ABC_DEF0 };
    const per_k = 3000;
    var k: i64 = 1;
    while (k <= 38) : (k += 1) {
        var i: usize = 0;
        while (i < per_k) : (i += 1) {
            // Vary magnitude: mask to a random bit length so small
            // dividends are covered alongside full-width ones.
            const bits: u8 = @intCast(rng.next() % 128 + 1); // 1...128
            const raw = rng.nextU128();
            const x = if (bits >= 128) raw else raw & ((@as(u128, 1) << @intCast(bits)) - 1);
            try check(x, k);
        }
    }
}
