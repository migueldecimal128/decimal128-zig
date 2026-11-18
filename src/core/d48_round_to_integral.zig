//! D48 round-to-integral (ties-to-away and toward-negative) and the exact
//! D48 → i64 conversion used by the integer-exponent math kernels (Swift
//! D48RoundToIntegral.swift).

const std = @import("std");
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const u320m = @import("../primitive/u320.zig");
const U192 = u320m.U192;
const U320 = u320m.U320;
const mulm = @import("../primitive/u320_mul.zig");
const recip = @import("../primitive/div_pow10_recipmul320.zig");
const residue = @import("../primitive/residue.zig");

const INT64_MIN: i64 = std.math.minInt(i64);

/// Rounds x to an integral value, ties away from zero (the exp range reduction).
pub fn d48_roundToIntegralTiesToAway(x: D48) D48 {
    const q = d48mod.d48_qExp(x);
    if (q >= 0) {
        return x; // already integral
    }
    const sign = d48mod.d48_signFlag(x);
    if (d48mod.d48_isZero(x)) {
        return d48mod.d48_fromSignQExp_160(sign, 0, U192.zero());
    }
    const qr = recip.divPow10_checked_q320res(d48mod.d48_u320(x), -q);
    var quot = qr.quot();
    if ((qr.residue == residue.RESIDUE_HALF) or (qr.residue == residue.RESIDUE_GT_HALF)) {
        quot = u320m.add_320_320x64(quot, 1); // ties away from zero
    }
    return d48mod.d48_fromSignQExp_160(sign, 0, quot.toU192());
}

/// floor(x): positive truncates toward zero; negative with any remainder steps
/// one more negative (magnitude + 1).
pub fn d48_roundToIntegralTowardNegative(x: D48) D48 {
    const q = d48mod.d48_qExp(x);
    if (q >= 0) {
        return x; // already integral
    }
    const sign = d48mod.d48_signFlag(x);
    if (d48mod.d48_isZero(x)) {
        return d48mod.d48_fromSignQExp_160(sign, 0, U192.zero());
    }
    const qr = recip.divPow10_checked_q320res(d48mod.d48_u320(x), -q);
    var quot = qr.quot();
    if (sign and (qr.residue != residue.RESIDUE_EXACT)) {
        quot = u320m.add_320_320x64(quot, 1);
    }
    return d48mod.d48_fromSignQExp_160(sign, 0, quot.toU192());
}

/// Returns x's exact integer value when x is an exact integer in i64 range;
/// otherwise the sentinel `i64.min`.
pub fn d48_toLongOrMin(x: D48) i64 {
    if (d48mod.d48_isZero(x)) {
        return 0;
    }
    const q = d48mod.d48_qExp(x);
    const sign = d48mod.d48_signFlag(x);
    const digitLen = d48mod.d48_digitLen(x);
    const c = d48mod.d48_u320(x);

    var mag: U320 = undefined;
    if (q == 0) {
        mag = c;
    } else if (q > 0) {
        if (q > 18) {
            return INT64_MIN;
        }
        mag = mulm.mulPow10_320(c, q); // <= 66 digits, fits U320
    } else {
        const dropDigits = -q;
        if (dropDigits >= digitLen) {
            return INT64_MIN; // |x| < 1
        }
        const qr = recip.divPow10_q320res(c, dropDigits);
        if (qr.residue != residue.RESIDUE_EXACT) {
            return INT64_MIN;
        }
        mag = qr.quot();
    }

    if ((mag.dw1() | mag.dw2() | mag.dw3() | mag.dw4()) != 0) {
        return INT64_MIN; // >= 2^64
    }
    const m: u64 = @bitCast(mag.dw0());
    if (sign) {
        if (m > @as(u64, std.math.maxInt(i64)) + 1) {
            return INT64_MIN;
        }
        return @bitCast(0 -% m); // -m
    }
    if (m > @as(u64, std.math.maxInt(i64))) {
        return INT64_MIN;
    }
    return @intCast(m);
}
