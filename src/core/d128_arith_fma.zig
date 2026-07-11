//! IEEE 754 fused multiply-add on D128: x·y + a with a single rounding. The
//! 128-bit-product fast path defers to add; the slow path aligns the wide U256
//! product against a and rounds once through finalize_256.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const addsub = @import("d128_arith_addsub.zig");
const finalize = @import("finalize.zig");
const div_pow10 = @import("div_pow10.zig");
const mul_pow10 = @import("../primitive/mul_pow10.zig");
const mul_256_128x128 = @import("../primitive/u256_mul.zig").mul_256_128x128;
const addsub256 = @import("../primitive/u256_addsub.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const ushr_64_64 = @import("../primitive/tier0.zig").ushr_64_64;
const U128 = @import("../primitive/u128.zig").U128;
const U256 = @import("../primitive/u256.zig").U256;
const verify = @import("../verify.zig").verify;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}
inline fn imax(a: i64, b: i64) i64 {
    return if (a > b) a else b;
}
inline fn isTowardNeg(rounding: Round) bool {
    return rounding.code == Round.ROUND_TOWARD_NEGATIVE.code;
}

pub fn d128_fma_rnd_ctxnull(x: D128, y: D128, av: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const prod = mul_256_128x128(x.ubdLo64, d.d128_hi49(x), y.ubdLo64, d.d128_hi49(y));
    const prodQExp = d.d128_qExp(x) + d.d128_qExp(y);
    const prodSignFlag = d.d128_signFlag(x) != d.d128_signFlag(y);
    // Fast path: product fits 128 bits, exponent in range, a finite.
    if (((prod.dw3() | prod.dw2()) == 0) and (ushr_64_64(prod.dw1(), 48) == 0) and (prodQExp >= -6176) and (prodQExp <= 6111) and d.d128_isFIN(av)) {
        const product = D128.from_sign_qexp_coeff(prodSignFlag, prodQExp, U128{ .v = prod.lo() });
        return addsub.d128_add_rnd_ctxnull(product, av, rounding, ctxnull);
    }
    return fmaSlow_rnd_ctxnull(x, y, av, prod, rounding, ctxnull);
}

pub fn d128_fma_tte(x: D128, y: D128, av: D128) D128 {
    return d128_fma_rnd_ctxnull(x, y, av, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_fma_rnd(x: D128, y: D128, av: D128, rnd: Round) D128 {
    return d128_fma_rnd_ctxnull(x, y, av, rnd, null);
}
pub fn d128_fma_ctx(x: D128, y: D128, av: D128, ctx: *Context) D128 {
    return d128_fma_rnd_ctxnull(x, y, av, ctx.round, ctx);
}

fn fmaSlow_rnd_ctxnull(x: D128, y: D128, av: D128, prod: U256, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isNAN(x) or d.d128_isNAN(y) or d.d128_isNAN(av)) {
        return fmaNanOperand_ctxnull(x, y, av, ctxnull);
    }
    // a is INF (and not NaN).
    if (d.d128_isINF(av)) {
        if ((d.d128_isZER(x) and d.d128_isINF(y)) or (d.d128_isINF(x) and d.d128_isZER(y))) {
            return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .MUL_ZERO_BY_INFINITY);
        }
        if (d.d128_isINF(x) or d.d128_isINF(y)) {
            const prodSign = d.d128_signFlag(x) != d.d128_signFlag(y);
            if (prodSign != d.d128_signFlag(av)) {
                return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .MAGNITUDE_SUBTRACTION_OF_INFINITIES);
            }
        }
        return av;
    }
    // a is FIN past this point.
    if ((d.d128_isZER(x) and d.d128_isINF(y)) or (d.d128_isINF(x) and d.d128_isZER(y))) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .MUL_ZERO_BY_INFINITY);
    }
    if (d.d128_isZER(x) or d.d128_isZER(y)) {
        return fmaZeroProd_ctxnull(x, y, av, rounding, ctxnull);
    }
    if (d.d128_isINF(x) or d.d128_isINF(y)) {
        const prodSign = d.d128_signFlag(x) != d.d128_signFlag(y);
        return fmaInfProdCtx(prodSign, av);
    }
    // x, y both FNZ; a is FIN.
    const prodSign = d.d128_signFlag(x) != d.d128_signFlag(y);
    const prodQ = d.d128_qExp(x) + d.d128_qExp(y);
    if (d.d128_isZER(av)) {
        return fmaFnzFnzZer_ctxnull(prodSign, prodQ, prod, av, rounding, ctxnull);
    }
    const zeroSign = isTowardNeg(rounding);
    const aCoeff128 = d.d128_u128(av);
    const aCoeff = U256.new(aCoeff128.dw0(), aCoeff128.dw1(), 0, 0);
    return addWideAndFinalize_rnd_ctxnull(prodSign, prodQ, prod, d.d128_signFlag(av), d.d128_qExp(av), aCoeff, zeroSign, rounding, ctxnull);
}

fn fmaNanOperand_ctxnull(x: D128, y: D128, av: D128, ctxnull: ?*Context) D128 {
    const hasSNAN = d.d128_isSNAN(x) or d.d128_isSNAN(y) or d.d128_isSNAN(av);

    var pickedNaN: D128 = undefined;
    if (hasSNAN) {
        pickedNaN = if (d.d128_isSNAN(x)) x else if (d.d128_isSNAN(y)) y else av;
    } else {
        pickedNaN = if (d.d128_isNAN(x)) x else if (d.d128_isNAN(y)) y else av;
    }

    const quieted = d.d128_quieted(pickedNaN);

    if (hasSNAN) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .SNAN_OPERAND, quieted);
    }
    const aIsTheOnlyNaN = !d.d128_isNAN(x) and !d.d128_isNAN(y) and d.d128_isNAN(av);
    if (aIsTheOnlyNaN) {
        if ((d.d128_isZER(x) and d.d128_isINF(y)) or (d.d128_isINF(x) and d.d128_isZER(y))) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .MUL_ZERO_BY_INFINITY, quieted);
        }
    }
    return quieted;
}

fn fmaZeroProd_ctxnull(x: D128, y: D128, av: D128, rounding: Round, ctxnull: ?*Context) D128 {
    _ = ctxnull;
    const prodSign = d.d128_signFlag(x) != d.d128_signFlag(y);
    const prodQ = d.d128_qExp(x) + d.d128_qExp(y);

    if (d.d128_isZER(av)) {
        const fmaSign = if (prodSign == d.d128_signFlag(av)) prodSign else isTowardNeg(rounding);
        return d.d128_zero(fmaSign, imin(prodQ, d.d128_qExp(av)));
    }
    if (prodQ < d.d128_qExp(av)) {
        return addsub.preferMinimumQExp_exact(av, prodQ);
    }
    return av;
}

fn fmaInfProdCtx(infSign: bool, av: D128) D128 {
    verify(!d.d128_isNAN(av) and d.d128_isFIN(av), "");
    return d.d128_infinity(infSign);
}

fn fmaFnzFnzZer_ctxnull(prodSign: bool, prodQ: i64, prod: U256, av: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const productD128 = finalize.finalize_256_ctxnull(prodSign, prodQ, prod, residue.RESIDUE_EXACT, rounding, ctxnull);
    if (d.d128_isFIN(productD128) and !d.d128_isZER(productD128)) {
        return addsub.preferMinimumQExp_exact(productD128, d.d128_qExp(av));
    }
    return productD128;
}

fn addWideAndFinalize_rnd_ctxnull(prodSign: bool, prodQ: i64, prodCoeff: U256, aSign: bool, aQ: i64, aCoeff: U256, zeroSign: bool, rounding: Round, ctxnull: ?*Context) D128 {
    var mSign: bool = undefined;
    var nSign: bool = undefined;
    var mQ: i64 = undefined;
    var nQ: i64 = undefined;
    var mCoeff: U256 = undefined;
    var nCoeff: U256 = undefined;
    if (prodQ >= aQ) {
        mSign = prodSign;
        mQ = prodQ;
        mCoeff = prodCoeff;
        nSign = aSign;
        nQ = aQ;
        nCoeff = aCoeff;
    } else {
        mSign = aSign;
        mQ = aQ;
        mCoeff = aCoeff;
        nSign = prodSign;
        nQ = prodQ;
        nCoeff = prodCoeff;
    }

    if (mSign == nSign) {
        return addWideAndFinalizeLikeSign_rnd_ctxnull(mSign, mQ, mCoeff, nQ, nCoeff, rounding, ctxnull);
    }
    return addWideAndFinalizeUnlikeSign_rnd_ctxnull(mSign, mQ, mCoeff, nSign, nQ, nCoeff, zeroSign, rounding, ctxnull);
}

fn addWideAndFinalizeLikeSign_rnd_ctxnull(sign: bool, mQ: i64, mCoeff: U256, nQ: i64, nCoeff: U256, rounding: Round, ctxnull: ?*Context) D128 {
    const qDelta = mQ - nQ;
    verify(qDelta >= 0, "");
    const mDigitLen = calc.digitLen_int_256(mCoeff.dw0(), mCoeff.dw1(), mCoeff.dw2(), mCoeff.dw3());
    const headroom = imax(0, 34 - mDigitLen);
    const shiftLeft = imin(qDelta, headroom);

    const mAligned = if (shiftLeft == 0) mCoeff else mul_pow10.mulPow10_256_256(mCoeff.dw0(), mCoeff.dw1(), mCoeff.dw2(), mCoeff.dw3(), shiftLeft);
    const qAlign = mQ - shiftLeft;
    const gap = qAlign - nQ;
    verify(gap >= 0, "");

    const qr = div_pow10.div_256_pow10_checked_q256res(nCoeff, gap);
    const nAligned = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
    const coeffSum = addsub256.add_256_256x256(mAligned.dw0(), mAligned.dw1(), mAligned.dw2(), mAligned.dw3(), nAligned.dw0(), nAligned.dw1(), nAligned.dw2(), nAligned.dw3());
    return finalize.finalize_256_ctxnull(sign, qAlign, coeffSum, qr.residue, rounding, ctxnull);
}

fn addWideAndFinalizeUnlikeSign_rnd_ctxnull(mSign: bool, mQ: i64, mCoeff: U256, nSign: bool, nQ: i64, nCoeff: U256, zeroSign: bool, rounding: Round, ctxnull: ?*Context) D128 {
    const qDelta = mQ - nQ;
    verify(qDelta >= 0, "");
    const mDigitLen = calc.digitLen_int_256(mCoeff.dw0(), mCoeff.dw1(), mCoeff.dw2(), mCoeff.dw3());
    const nDigitLen = calc.digitLen_int_256(nCoeff.dw0(), nCoeff.dw1(), nCoeff.dw2(), nCoeff.dw3());
    const maxCancellation = imin(mDigitLen, nDigitLen);
    const guardDigit: i64 = 1;
    const headroom = imax(0, 34 + maxCancellation + guardDigit - mDigitLen);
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
        return d.d128_zero(zeroSign, qAlign);
    }
    if (ds.swap) {
        return finalize.finalize_256_ctxnull(nSign, qAlign, diff, res, rounding, ctxnull);
    }
    if (res == residue.RESIDUE_EXACT) {
        return finalize.finalize_256_ctxnull(mSign, qAlign, diff, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    const diffMinus1 = addsub256.sub_256_256x256(diff.dw0(), diff.dw1(), diff.dw2(), diff.dw3(), 1, 0, 0, 0);
    return finalize.finalize_256_ctxnull(mSign, qAlign, diffMinus1, residue.residueSubtractionInverse(res), rounding, ctxnull);
}

const expect = std.testing.expect;

fn eq(dd: D128, sign: bool, qExp: i64, coeff: u128) bool {
    return (d.d128_isNegative(dd) == sign) and (d.d128_qExp(dd) == qExp) and (d.d128_u128(dd).v == coeff);
}

test "fma single rounding" {
    // 3*4 + 5 = 17.
    try expect(eq(d128_fma_tte(d.decimalFNZ_64x64(false, 0, 3, 0), d.decimalFNZ_64x64(false, 0, 4, 0), d.decimalFNZ_64x64(false, 0, 5, 0)), false, 0, 17));
    // 2*3 - 6 = 0.
    try expect(d.d128_isZER(d128_fma_tte(d.decimalFNZ_64x64(false, 0, 2, 0), d.decimalFNZ_64x64(false, 0, 3, 0), d.decimalFNZ_64x64(true, 0, 6, 0))));
}

test "fma special cases" {
    // 0*inf + 1 = NaN.
    try expect(d.d128_isQNAN(d128_fma_tte(d.d128_zero(false, 0), d.D128_POS_INFINITY, d.decimalFNZ_64x64(false, 0, 1, 0))));
    // inf*2 + (-inf) = NaN.
    try expect(d.d128_isQNAN(d128_fma_tte(d.D128_POS_INFINITY, d.decimalFNZ_64x64(false, 0, 2, 0), d.D128_NEG_INFINITY)));
    // 2*3 + inf = inf.
    try expect(d.d128_isINF(d128_fma_tte(d.decimalFNZ_64x64(false, 0, 2, 0), d.decimalFNZ_64x64(false, 0, 3, 0), d.D128_POS_INFINITY)));
}

test "fma exact single rounding beats separate mul+add" {
    // A classic: fma preserves the low product bits before adding.
    // 1e20 * 1e20 + 1 = 10^40 + 1, which rounds to 10^33 (34 digits) at qExp 7.
    const big = d.decimalFNZ_128(false, 0, U128{ .v = std.math.pow(u128, 10, 20) });
    const r = d128_fma_tte(big, big, d.decimalFNZ_64x64(false, 0, 1, 0));
    try expect(eq(r, false, 7, std.math.pow(u128, 10, 33)));
}
