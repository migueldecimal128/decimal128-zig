//! D38 fused multiply-add (round-half-even): x·y + c in one rounding step. The
//! product is a wide U256; d38_addWide aligns it against c and rounds once.

const std = @import("std");
const d38mod = @import("d38.zig");
const D38 = d38mod.D38;
const d38fin = @import("d38_finalize.zig");
const U256 = @import("../primitive/u256.zig").U256;
const arith = @import("../primitive/u128_arith.zig");
const addsub256 = @import("../primitive/u256_addsub.zig");
const mul_pow10 = @import("../primitive/mul_pow10.zig");
const mul_256_128x128 = @import("../primitive/u256_mul.zig").mul_256_128x128;
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const div_pow10 = @import("div_pow10.zig");
const verify = @import("../verify.zig").verify;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}
inline fn imax(a: i64, b: i64) i64 {
    return if (a > b) a else b;
}

// D38_EXACT_ALIGN_DIGITS bounds how far m may be scaled up so that alignment is exact.
// Both operands are then below 10^76 (callers pass at most 76-digit coefficients),
// so their sum is below 2*10^76 < 2^256.
const D38_EXACT_ALIGN_DIGITS: i64 = 76;

// |m| + |n| >= |m|, no cancellation. If scaling m by the whole exponent gap keeps it
// within D38_EXACT_ALIGN_DIGITS, the alignment is exact and d38_finalize_256 does the
// only divide. Otherwise m is scaled toward 38 digits and n is aligned down (its
// truncated tail captured as residue).
fn d38_addWideLikeSign(sign: bool, mQ: i64, mCoeff: U256, nQ: i64, nCoeff: U256) D38 {
    const qDelta = mQ - nQ;
    verify(qDelta >= 0, "");
    const mDigitLen = calc.digitLen_int_256(mCoeff.dw0(), mCoeff.dw1(), mCoeff.dw2(), mCoeff.dw3());
    var shiftLeft = qDelta;
    if (qDelta > D38_EXACT_ALIGN_DIGITS - mDigitLen) {
        shiftLeft = imin(qDelta, imax(0, 38 - mDigitLen));
    }

    const mAligned = if (shiftLeft == 0) mCoeff else mul_pow10.mulPow10_256_256(mCoeff.dw0(), mCoeff.dw1(), mCoeff.dw2(), mCoeff.dw3(), shiftLeft);
    const qAlign = mQ - shiftLeft;
    const gap = qAlign - nQ;
    verify(gap >= 0, "");

    const qr = div_pow10.div_256_pow10_checked_q256res(nCoeff, gap);
    const nAligned = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
    const coeffSum = addsub256.add_256_256x256(mAligned.dw0(), mAligned.dw1(), mAligned.dw2(), mAligned.dw3(), nAligned.dw0(), nAligned.dw1(), nAligned.dw2(), nAligned.dw3());
    return d38fin.d38_finalize_256(sign, qAlign, coeffSum, qr.residue);
}

fn d38_addWideUnlikeSign(mSign: bool, mQ: i64, mCoeff: U256, nSign: bool, nQ: i64, nCoeff: U256) D38 {
    const qDelta = mQ - nQ;
    verify(qDelta >= 0, "");
    const mDigitLen = calc.digitLen_int_256(mCoeff.dw0(), mCoeff.dw1(), mCoeff.dw2(), mCoeff.dw3());
    // Shift m left as far as U256 capacity (77 digits) allows → exact when
    // cancellation can matter.
    const headroom = imax(0, 77 - mDigitLen);
    const shiftLeft = imin(qDelta, headroom);

    const mAligned = if (shiftLeft == 0) mCoeff else mul_pow10.mulPow10_256_256(mCoeff.dw0(), mCoeff.dw1(), mCoeff.dw2(), mCoeff.dw3(), shiftLeft);
    const qAlign = mQ - shiftLeft;
    const gap = qAlign - nQ;
    verify(gap >= 0, "");

    const qr = div_pow10.div_256_pow10_checked_q256res(nCoeff, gap);
    const nAligned = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
    const res = qr.residue;

    const ds = addsub256.subAbs_d256swap_256x256(mAligned.dw0(), mAligned.dw1(), mAligned.dw2(), mAligned.dw3(), nAligned.dw0(), nAligned.dw1(), nAligned.dw2(), nAligned.dw3());
    const diff = U256.new(ds.diffDw0, ds.diffDw1, ds.diffDw2, ds.diffDw3);
    if ((diff.v == 0) and (res == residue.RESIDUE_EXACT)) {
        return d38mod.D38_ZERO;
    }
    if (ds.swap) {
        // |n| > |m|: result takes n's sign; m was exact, no inversion.
        return d38fin.d38_finalize_256(nSign, qAlign, diff, res);
    }
    // |m| >= |n|: result takes m's sign; a non-exact n-residue means diff is one
    // ULP too large by a sub-ULP amount — decrement and invert the residue.
    if (res == residue.RESIDUE_EXACT) {
        return d38fin.d38_finalize_256(mSign, qAlign, diff, residue.RESIDUE_EXACT);
    }
    const dec = addsub256.sub_256_256x256(diff.dw0(), diff.dw1(), diff.dw2(), diff.dw3(), 1, 0, 0, 0);
    return d38fin.d38_finalize_256(mSign, qAlign, dec, residue.residueSubtractionInverse(res));
}

pub fn d38_addWide(prodSign: bool, prodQ: i64, prodCoeff: U256, cSign: bool, cQ: i64, cCoeff: U256) D38 {
    // m = side with the larger qExp; n = the other.
    var mSign: bool = undefined;
    var nSign: bool = undefined;
    var mQ: i64 = undefined;
    var nQ: i64 = undefined;
    var mCoeff: U256 = undefined;
    var nCoeff: U256 = undefined;
    if (prodQ >= cQ) {
        mSign = prodSign;
        mQ = prodQ;
        mCoeff = prodCoeff;
        nSign = cSign;
        nQ = cQ;
        nCoeff = cCoeff;
    } else {
        mSign = cSign;
        mQ = cQ;
        mCoeff = cCoeff;
        nSign = prodSign;
        nQ = prodQ;
        nCoeff = prodCoeff;
    }
    if (mSign == nSign) {
        return d38_addWideLikeSign(mSign, mQ, mCoeff, nQ, nCoeff);
    }
    return d38_addWideUnlikeSign(mSign, mQ, mCoeff, nSign, nQ, nCoeff);
}

pub fn d38_fma(x: D38, y: D38, c: D38) D38 {
    const prod = mul_256_128x128(x.coeffLo64, x.coeffHi64, y.coeffLo64, y.coeffHi64);
    if (prod.v == 0) {
        return c; // x*y == 0 → result is exactly c
    }
    const prodSign = d38mod.d38_signFlag(x) != d38mod.d38_signFlag(y);
    const prodQ = d38mod.d38_qExp(x) + d38mod.d38_qExp(y);
    if (d38mod.d38_isZero(c)) {
        return d38fin.d38_finalize_256(prodSign, prodQ, prod, residue.RESIDUE_EXACT);
    }
    const cCoeff = U256.new(c.coeffLo64, c.coeffHi64, 0, 0);
    return d38_addWide(prodSign, prodQ, prod, d38mod.d38_signFlag(c), d38mod.d38_qExp(c), cCoeff);
}

const expect = std.testing.expect;

fn d38eq(d: D38, sign: bool, qExp: i64, coeff: u128) bool {
    return (d38mod.d38_signFlag(d) == sign) and (d38mod.d38_qExp(d) == qExp) and (d38mod.d38_u128(d).v == coeff);
}

test "fma basic: 3*4 + 5 = 17" {
    const r = d38_fma(d38mod.d38_fromSignQExp_64x64(false, 0, 3, 0), d38mod.d38_fromSignQExp_64x64(false, 0, 4, 0), d38mod.d38_fromSignQExp_64x64(false, 0, 5, 0));
    try expect(d38eq(r, false, 0, 17));
}

test "fma with zero addend and zero product" {
    // 6*7 + 0 = 42.
    const r = d38_fma(d38mod.d38_fromSignQExp_64x64(false, 0, 6, 0), d38mod.d38_fromSignQExp_64x64(false, 0, 7, 0), d38mod.D38_ZERO);
    try expect(d38eq(r, false, 0, 42));
    // 0*5 + 9 = 9 exactly.
    const c = d38mod.d38_fromSignQExp_64x64(false, 0, 9, 0);
    try expect(d38eq(d38_fma(d38mod.D38_ZERO, d38mod.d38_fromSignQExp_64x64(false, 0, 5, 0), c), false, 0, 9));
}

test "fma cancellation: 2*3 - 6 = 0" {
    const r = d38_fma(d38mod.d38_fromSignQExp_64x64(false, 0, 2, 0), d38mod.d38_fromSignQExp_64x64(false, 0, 3, 0), d38mod.d38_fromSignQExp_64x64(true, 0, 6, 0));
    try expect(d38mod.d38_isZero(r));
}
