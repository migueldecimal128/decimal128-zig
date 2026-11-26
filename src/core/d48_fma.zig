//! D48 fused multiply-add (round-half-even): x * y + c in one rounding step. The
//! product is an exact U320 (<= 96 digits); d48_addWide aligns it against c and rounds
//! once. Sizing (D48ZigPrototypeWorkOrder.md Section 2): the like-sign sum stays
//! < 10^96, the unlike-sign shift fills U320 to 96 digits. There is no exact-alignment
//! shortcut: it measured no gain.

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
/// value c, rounded once. Also exp's range reduction x - n*ln10.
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

/// D48 fused multiply-add (ties-to-even): x*y + c with one rounding.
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
