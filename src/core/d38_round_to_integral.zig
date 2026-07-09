//! D38 round-to-integral (ties-to-away and toward-negative) and the exact
//! D38 → i64 conversion used by the integer-exponent math kernels.

const std = @import("std");
const d38mod = @import("d38.zig");
const D38 = d38mod.D38;
const div_pow10 = @import("div_pow10.zig");
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const arith = @import("../primitive/u128_arith.zig");
const residue = @import("../primitive/residue.zig");

const INT64_MIN: i64 = std.math.minInt(i64);

pub fn d38_roundToIntegralTiesToAway(x: D38) D38 {
    const q = d38mod.d38_qExp(x);
    if (q >= 0) {
        return x; // already integral
    }
    if (d38mod.d38_isZero(x)) {
        return d38mod.d38_fromSignQExp_64x64(d38mod.d38_signFlag(x), 0, 0, 0);
    }
    const sign = d38mod.d38_signFlag(x);
    const dropDigits = -q;
    const qr = div_pow10.div_128_pow10_checked_q128res(d38mod.d38_u128(x), dropDigits);
    var quot = arith.fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1);
    if ((qr.residue == residue.RESIDUE_HALF) or (qr.residue == residue.RESIDUE_GT_HALF)) {
        quot = arith.add_128_128x128(quot.dw0(), quot.dw1(), 1, 0); // ties away from zero
    }
    if (arith.isZero_bool_128(quot.dw0(), quot.dw1())) {
        return d38mod.d38_fromSignQExp_64x64(sign, 0, 0, 0);
    }
    return d38mod.d38_fromSignQExp_64x64(sign, 0, quot.dw0(), quot.dw1());
}

pub fn d38_roundToIntegralTowardNegative(x: D38) D38 {
    const q = d38mod.d38_qExp(x);
    if (q >= 0) {
        return x; // already integral
    }
    if (d38mod.d38_isZero(x)) {
        return d38mod.d38_fromSignQExp_64x64(d38mod.d38_signFlag(x), 0, 0, 0);
    }
    const sign = d38mod.d38_signFlag(x);
    const dropDigits = -q;
    const qr = div_pow10.div_128_pow10_checked_q128res(d38mod.d38_u128(x), dropDigits);
    var quot = arith.fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1);
    // floor: positive truncates toward zero; negative with any remainder steps
    // one more negative (magnitude + 1).
    if (sign and (qr.residue != residue.RESIDUE_EXACT)) {
        quot = arith.add_128_128x128(quot.dw0(), quot.dw1(), 1, 0);
    }
    if (arith.isZero_bool_128(quot.dw0(), quot.dw1())) {
        return d38mod.d38_fromSignQExp_64x64(sign, 0, 0, 0);
    }
    return d38mod.d38_fromSignQExp_64x64(sign, 0, quot.dw0(), quot.dw1());
}

/// Exact D38 → i64, or INT64_MIN when x is non-integral or out of range.
pub fn d38_toLongOrMin(x: D38) i64 {
    if (d38mod.d38_isZero(x)) {
        return 0;
    }
    const q = d38mod.d38_qExp(x);
    const sign = d38mod.d38_signFlag(x);
    const digitLen = d38mod.d38_digitLen(x);
    const u128v = d38mod.d38_u128(x);

    var mag: @TypeOf(u128v) = undefined;
    if (q == 0) {
        mag = u128v;
    } else if (q > 0) {
        if (q > 18) return INT64_MIN;
        mag = mulPow10_128_128(u128v.dw0(), u128v.dw1(), q); // <= 19 digits, fits U128
    } else {
        const dropDigits = -q;
        if (dropDigits >= digitLen) return INT64_MIN; // |x| < 1
        const qr = div_pow10.div_128_pow10_q128res(u128v, dropDigits);
        if (qr.residue != residue.RESIDUE_EXACT) return INT64_MIN;
        mag = arith.fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1);
    }

    if (mag.dw1() != 0) return INT64_MIN; // >= 2^64
    const m: u64 = @bitCast(mag.dw0());
    if (sign) {
        if (m > @as(u64, std.math.maxInt(i64)) + 1) return INT64_MIN;
        return @bitCast(0 -% m); // -m
    }
    if (m > @as(u64, std.math.maxInt(i64))) return INT64_MIN;
    return @intCast(m);
}

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "round to integral ties-to-away" {
    // 2.5 → 3 (away), 3.5 → 4, -2.5 → -3.
    try expect(d38mod.d38_u128(d38_roundToIntegralTiesToAway(d38mod.d38_fromSignQExp_64x64(false, -1, 25, 0))).v == 3);
    try expect(d38mod.d38_u128(d38_roundToIntegralTiesToAway(d38mod.d38_fromSignQExp_64x64(false, -1, 35, 0))).v == 4);
    const neg = d38_roundToIntegralTiesToAway(d38mod.d38_fromSignQExp_64x64(true, -1, 25, 0));
    try expect(d38mod.d38_signFlag(neg) and d38mod.d38_u128(neg).v == 3);
    // 2 stays 2 (already integral).
    try expect(d38mod.d38_u128(d38_roundToIntegralTiesToAway(d38mod.d38_fromSignQExp_64x64(false, 0, 2, 0))).v == 2);
}

test "round to integral toward-negative (floor)" {
    // 2.7 → 2, -2.1 → -3.
    try expect(d38mod.d38_u128(d38_roundToIntegralTowardNegative(d38mod.d38_fromSignQExp_64x64(false, -1, 27, 0))).v == 2);
    const neg = d38_roundToIntegralTowardNegative(d38mod.d38_fromSignQExp_64x64(true, -1, 21, 0));
    try expect(d38mod.d38_signFlag(neg) and d38mod.d38_u128(neg).v == 3);
}

test "d38 to long: exact integers and out-of-range" {
    try expectEqual(@as(i64, 0), d38_toLongOrMin(d38mod.D38_ZERO));
    try expectEqual(@as(i64, 500), d38_toLongOrMin(d38mod.d38_fromSignQExp_64x64(false, 2, 5, 0))); // 5e2
    try expectEqual(@as(i64, -42), d38_toLongOrMin(d38mod.d38_fromSignQExp_64x64(true, 0, 42, 0)));
    // 25e-1 = 2.5 is non-integral → INT64_MIN.
    try expectEqual(INT64_MIN, d38_toLongOrMin(d38mod.d38_fromSignQExp_64x64(false, -1, 25, 0)));
    // 100e-2 = 1 exactly.
    try expectEqual(@as(i64, 1), d38_toLongOrMin(d38mod.d38_fromSignQExp_64x64(false, -2, 100, 0)));
}
