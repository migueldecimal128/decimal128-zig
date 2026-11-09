//! D48 fused multiply-add (round-half-even): x·y + c in one rounding step.
//! Mirrors d38_fma.zig (Swift D48Fma.swift). The product is an exact U320 (<= 96 digits);
//! d48_addWide aligns it against c and rounds once. Sizing (work order §2): the
//! like-sign sum stays < 10^96, the unlike-sign shift fills u320 to 96 digits.

const std = @import("std");
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const d48fin = @import("d48_finalize.zig");
const u320m = @import("../primitive/u320.zig");
const U320 = u320m.U320;
const mulm = @import("../primitive/u320_mul.zig");
const pow10m = @import("../primitive/u320_pow10.zig");
const recip = @import("../primitive/div_pow10_recipmul320.zig");
const residue = @import("../primitive/residue.zig");
const verify = @import("../verify.zig").verify;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}
inline fn imax(a: i64, b: i64) i64 {
    return if (a > b) a else b;
}

fn d48_addWideLikeSign(sign: bool, mQ: i64, mCoeff: U320, nQ: i64, nCoeff: U320) D48 {
    const qDelta = mQ - nQ;
    verify(qDelta >= 0, "");
    const mDigitLen = pow10m.digitLen_320(mCoeff);
    const headroom = imax(0, 48 - mDigitLen);
    const shiftLeft = imin(qDelta, headroom);

    const mAligned = if (shiftLeft == 0) mCoeff else mulm.mulPow10_320(mCoeff, shiftLeft);
    const qAlign = mQ - shiftLeft;
    const gap = qAlign - nQ;
    verify(gap >= 0, "");

    const qr = recip.divPow10_checked_q320res(nCoeff, gap);
    const coeffSum = u320m.add_320_320x320(mAligned, qr.quot()); // < 10^96 (sizing §2)
    return d48fin.d48_finalize_320(sign, qAlign, coeffSum, qr.residue);
}

fn d48_addWideUnlikeSign(mSign: bool, mQ: i64, mCoeff: U320, nSign: bool, nQ: i64, nCoeff: U320) D48 {
    const qDelta = mQ - nQ;
    verify(qDelta >= 0, "");
    const mDigitLen = pow10m.digitLen_320(mCoeff);
    // Shift m left as far as u320 capacity (96 digits) allows → exact when
    // cancellation can matter.
    const headroom = imax(0, 96 - mDigitLen);
    const shiftLeft = imin(qDelta, headroom);

    const mAligned = if (shiftLeft == 0) mCoeff else mulm.mulPow10_320(mCoeff, shiftLeft);
    const qAlign = mQ - shiftLeft;
    const gap = qAlign - nQ;
    verify(gap >= 0, "");

    const qr = recip.divPow10_checked_q320res(nCoeff, gap);
    const nAligned = qr.quot();
    const res = qr.residue;

    const c = u320m.cmp_int_320x320(mAligned, nAligned);
    if ((c == 0) and (res == residue.RESIDUE_EXACT)) {
        return d48mod.D48_ZERO;
    }
    if (c < 0) {
        // |n| > |m|: result takes n's sign; m was exact, no inversion.
        return d48fin.d48_finalize_320(nSign, qAlign, u320m.sub_320_320x320(nAligned, mAligned), res);
    }
    const diff = u320m.sub_320_320x320(mAligned, nAligned);
    // |m| >= |n|: result takes m's sign; a non-exact n-residue means diff is one
    // ULP too large by a sub-ULP amount — decrement and invert the residue.
    if (res == residue.RESIDUE_EXACT) {
        return d48fin.d48_finalize_320(mSign, qAlign, diff, residue.RESIDUE_EXACT);
    }
    return d48fin.d48_finalize_320(mSign, qAlign, u320m.sub_320_320x320(diff, U320.fromDw0(1)), residue.residueSubtractionInverse(res));
}

/// prod + c for an exact wide product (sign, qExp, U320 coefficient) and a
/// value c, rounded once. Also exp's range reduction x − n·ln10.
pub fn d48_addWide(prodSign: bool, prodQ: i64, prodCoeff: U320, cSign: bool, cQ: i64, cCoeff: U320) D48 {
    // m = side with the larger qExp; n = the other.
    if (prodQ >= cQ) {
        if (prodSign == cSign) {
            return d48_addWideLikeSign(prodSign, prodQ, prodCoeff, cQ, cCoeff);
        }
        return d48_addWideUnlikeSign(prodSign, prodQ, prodCoeff, cSign, cQ, cCoeff);
    }
    if (prodSign == cSign) {
        return d48_addWideLikeSign(cSign, cQ, cCoeff, prodQ, prodCoeff);
    }
    return d48_addWideUnlikeSign(cSign, cQ, cCoeff, prodSign, prodQ, prodCoeff);
}

pub fn d48_fma(x: D48, y: D48, c: D48) D48 {
    const prod = mulm.mul_320_192x192(d48mod.d48_u160(x), d48mod.d48_u160(y));
    if (prod.isZero()) {
        return c; // x*y == 0 → result is exactly c
    }
    const prodSign = d48mod.d48_signFlag(x) != d48mod.d48_signFlag(y);
    const prodQ = d48mod.d48_qExp(x) + d48mod.d48_qExp(y);
    if (d48mod.d48_isZero(c)) {
        return d48fin.d48_finalize_320(prodSign, prodQ, prod, residue.RESIDUE_EXACT);
    }
    return d48_addWide(prodSign, prodQ, prod, d48mod.d48_signFlag(c), d48mod.d48_qExp(c), d48mod.d48_u320(c));
}

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

fn d48eq(d: D48, sign: bool, qExp: i64, coeff: u192) bool {
    return (d48mod.d48_signFlag(d) == sign) and (d48mod.d48_qExp(d) == qExp) and (d48mod.d48_u160(d).v == coeff);
}
fn f(sign: bool, qExp: i64, c: u192) D48 {
    return d48mod.d48_fromSignQExp_160(sign, qExp, .{ .v = c });
}

test "d48 fma basic and cancellation" {
    try expect(d48eq(d48_fma(f(false, 0, 3), f(false, 0, 4), f(false, 0, 5)), false, 0, 17));
    try expect(d48mod.d48_isZero(d48_fma(f(false, 0, 3), f(false, 0, 4), f(true, 0, 12))));
}

test "d48 fma worst-case like-sign sum stays below 10^96" {
    // x = y = c = 10^48 - 1 at every exponent gap 0..200 (work order §2).
    const nines: u192 = std.math.pow(u192, 10, 48) - 1;
    var gap: i64 = -200;
    while (gap <= 200) : (gap += 1) {
        const r = d48_fma(f(false, 0, nines), f(false, 0, nines), f(false, gap, nines));
        try expectEqual(@as(i64, 48), d48mod.d48_digitLen(r));
    }
}
