//! Native-`u320` helpers for the D48 prototype (D48ZigPrototypeWorkOrder.md
//! Phase 1). Zig's native wide integers do the arithmetic. Native `/` and `%` on
//! `u320` compile to a bit-serial loop (slow but exact), so every D48 division
//! by a power of ten goes through `divPow10_q320res` / `divPow10_checked_q320res`
//! here. Phase 6 replaces their bodies with reciprocal-multiply kernels in one
//! place, keeping the native forms as the test oracle.

const std = @import("std");
const residue = @import("residue.zig");
const Residue = residue.Residue;
const verify = @import("../verify.zig").verify;
const recipmul320 = @import("div_pow10_recipmul320.zig");

/// Largest power of ten held: 10^96 < 2^320 ≈ 2.14·10^96.
pub const POW10_320_MAX: i64 = 96;

const POW10_320: [97]u320 = blk: {
    var t: [97]u320 = undefined;
    var p: u320 = 1;
    for (0..97) |i| {
        t[i] = p;
        if (i < 96) p *= 10;
    }
    break :blk t;
};

pub inline fn pow10_320(k: i64) u320 {
    verify((k >= 0) and (k <= POW10_320_MAX), "");
    return POW10_320[@intCast(k)];
}

pub inline fn bitLen_320(x: u320) i64 {
    return 320 - @as(i64, @clz(x));
}

/// Decimal digit count; 0 for x == 0 (same convention as digitLen_int_128).
pub fn digitLen_320(x: u320) i64 {
    const lo = (bitLen_320(x) * 1233) >> 12;
    if (x < POW10_320[@intCast(lo)]) {
        return lo;
    }
    return lo + 1;
}

/// Residue of `rem` against `divisor` (0 <= rem < divisor <= 10^96).
pub fn residueFromRemainderDivisor_320(rem: u320, divisor: u320) Residue {
    verify(rem < divisor, "");
    if (rem == 0) {
        return residue.RESIDUE_EXACT;
    }
    const twice = rem << 1; // divisor < 2^319, so no overflow
    if (twice < divisor) return residue.RESIDUE_LT_HALF;
    if (twice == divisor) return residue.RESIDUE_HALF;
    return residue.RESIDUE_GT_HALF;
}

pub const Quot320Residue = struct {
    quot: u320,
    residue: Residue,
};

/// x / 10^k with the residue of the discarded digits, 0 <= k <= 96, x < 10^96.
/// Reciprocal-multiply kernel (Phase 6).
pub fn divPow10_q320res(x: u320, k: i64) Quot320Residue {
    if (k == 0) {
        return .{ .quot = x, .residue = residue.RESIDUE_EXACT };
    }
    return recipmul320.divPow10_q320res_320_recipmul(x, k);
}

/// Native-division form: the kernels' test oracle.
pub fn divPow10_q320res_native(x: u320, k: i64) Quot320Residue {
    const p = pow10_320(k);
    return .{ .quot = x / p, .residue = residueFromRemainderDivisor_320(x % p, p) };
}

/// As divPow10_q320res, but any k >= 0 (k beyond the digit count gives quot 0).
pub fn divPow10_checked_q320res(x: u320, k: i64) Quot320Residue {
    verify(k >= 0, "");
    if (k <= POW10_320_MAX) {
        return divPow10_q320res(x, k);
    }
    // x < 10^96 <= 10^(k-1), so 2x < 10^k: below half unless x is zero.
    return .{ .quot = 0, .residue = if (x == 0) residue.RESIDUE_EXACT else residue.RESIDUE_LT_HALF };
}

/// x · 10^k; the caller guarantees the product fits.
pub inline fn mulPow10_320(x: u320, k: i64) u320 {
    return x * pow10_320(k);
}

// MARK: - Tests

const expectEqual = std.testing.expectEqual;

test "pow10_320 and digitLen_320 at the boundaries" {
    try expectEqual(@as(i64, 0), digitLen_320(0));
    try expectEqual(@as(i64, 1), digitLen_320(9));
    try expectEqual(@as(i64, 2), digitLen_320(10));
    var k: i64 = 1;
    while (k <= 96) : (k += 1) {
        try expectEqual(k + 1, digitLen_320(pow10_320(k)));
        try expectEqual(k, digitLen_320(pow10_320(k) - 1));
    }
    try expectEqual(@as(i64, 97), digitLen_320(std.math.maxInt(u320))); // 2.1e96
}

test "divPow10 residues" {
    try expectEqual(residue.RESIDUE_EXACT, divPow10_q320res(1200, 2).residue);
    try expectEqual(residue.RESIDUE_LT_HALF, divPow10_q320res(1249, 2).residue);
    try expectEqual(residue.RESIDUE_HALF, divPow10_q320res(1250, 2).residue);
    try expectEqual(residue.RESIDUE_GT_HALF, divPow10_q320res(1251, 2).residue);
    try expectEqual(@as(u320, 12), divPow10_q320res(1251, 2).quot);
    const far = divPow10_checked_q320res(pow10_320(96) - 1, 200);
    try expectEqual(@as(u320, 0), far.quot);
    try expectEqual(residue.RESIDUE_LT_HALF, far.residue);
    try expectEqual(residue.RESIDUE_GT_HALF, divPow10_checked_q320res(pow10_320(96) - 1, 96).residue);
}
