//! D48 round-to-integral (ties-to-away and toward-negative) and the exact
//! D48 → i64 conversion used by the integer-exponent math kernels.

const std = @import("std");
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const n320 = @import("../primitive/u320_native.zig");
const residue = @import("../primitive/residue.zig");

const INT64_MIN: i64 = std.math.minInt(i64);

pub fn d48_roundToIntegralTiesToAway(x: D48) D48 {
    const q = d48mod.d48_qExp(x);
    if (q >= 0) {
        return x; // already integral
    }
    const sign = d48mod.d48_signFlag(x);
    if (d48mod.d48_isZero(x)) {
        return d48mod.d48_fromSignQExp_160(sign, 0, 0);
    }
    const qr = n320.divPow10_checked_q320res(d48mod.d48_u320(x), -q);
    var quot = qr.quot;
    if ((qr.residue == residue.RESIDUE_HALF) or (qr.residue == residue.RESIDUE_GT_HALF)) {
        quot += 1; // ties away from zero
    }
    return d48mod.d48_fromSignQExp_160(sign, 0, @intCast(quot));
}

pub fn d48_roundToIntegralTowardNegative(x: D48) D48 {
    const q = d48mod.d48_qExp(x);
    if (q >= 0) {
        return x; // already integral
    }
    const sign = d48mod.d48_signFlag(x);
    if (d48mod.d48_isZero(x)) {
        return d48mod.d48_fromSignQExp_160(sign, 0, 0);
    }
    const qr = n320.divPow10_checked_q320res(d48mod.d48_u320(x), -q);
    var quot = qr.quot;
    // floor: positive truncates toward zero; negative with any remainder steps
    // one more negative (magnitude + 1).
    if (sign and (qr.residue != residue.RESIDUE_EXACT)) {
        quot += 1;
    }
    return d48mod.d48_fromSignQExp_160(sign, 0, @intCast(quot));
}

/// Exact D48 → i64, or INT64_MIN when x is non-integral or out of range.
pub fn d48_toLongOrMin(x: D48) i64 {
    if (d48mod.d48_isZero(x)) {
        return 0;
    }
    const q = d48mod.d48_qExp(x);
    const sign = d48mod.d48_signFlag(x);
    const digitLen = d48mod.d48_digitLen(x);
    const c = d48mod.d48_u320(x);

    var mag: u320 = undefined;
    if (q == 0) {
        mag = c;
    } else if (q > 0) {
        if (q > 18) return INT64_MIN;
        mag = n320.mulPow10_320(c, q); // <= 66 digits, fits u320
    } else {
        const dropDigits = -q;
        if (dropDigits >= digitLen) return INT64_MIN; // |x| < 1
        const qr = n320.divPow10_q320res(c, dropDigits);
        if (qr.residue != residue.RESIDUE_EXACT) return INT64_MIN;
        mag = qr.quot;
    }

    if (mag > std.math.maxInt(u64)) return INT64_MIN; // >= 2^64
    const m: u64 = @intCast(mag);
    if (sign) {
        if (m > @as(u64, std.math.maxInt(i64)) + 1) return INT64_MIN;
        return @bitCast(0 -% m); // -m
    }
    if (m > @as(u64, std.math.maxInt(i64))) return INT64_MIN;
    return @intCast(m);
}

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "d48 round to integral" {
    const f = d48mod.d48_fromSignQExp_160;
    try expectEqual(@as(u160, 3), d48mod.d48_u160(d48_roundToIntegralTiesToAway(f(false, -1, 25))));
    const neg = d48_roundToIntegralTiesToAway(f(true, -1, 25));
    try expect(d48mod.d48_signFlag(neg) and d48mod.d48_u160(neg) == 3);
    try expectEqual(@as(u160, 2), d48mod.d48_u160(d48_roundToIntegralTowardNegative(f(false, -1, 27))));
    const fl = d48_roundToIntegralTowardNegative(f(true, -1, 21));
    try expect(d48mod.d48_signFlag(fl) and d48mod.d48_u160(fl) == 3);
    // A tiny value far below 1: drops more digits than it has.
    try expectEqual(@as(u160, 0), d48mod.d48_u160(d48_roundToIntegralTiesToAway(f(false, -200, 7))));
    try expectEqual(@as(u160, 1), d48mod.d48_u160(d48_roundToIntegralTowardNegative(f(true, -200, 7))));
}

test "d48 to long" {
    const f = d48mod.d48_fromSignQExp_160;
    try expectEqual(@as(i64, 0), d48_toLongOrMin(d48mod.D48_ZERO));
    try expectEqual(@as(i64, 500), d48_toLongOrMin(f(false, 2, 5)));
    try expectEqual(@as(i64, -42), d48_toLongOrMin(f(true, 0, 42)));
    try expectEqual(INT64_MIN, d48_toLongOrMin(f(false, -1, 25)));
    try expectEqual(@as(i64, 1), d48_toLongOrMin(f(false, -2, 100)));
    try expectEqual(@as(i64, std.math.minInt(i64)), d48_toLongOrMin(f(true, 0, @as(u160, 1) << 63)));
}
