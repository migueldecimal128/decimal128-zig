//! Fused multiply-add: x * y + a with a single rounding (IEEE 754-2019).
//! `d128_fma_rnd_ctxnull` is the general body; the `_tte`, `_rnd` and `_ctx` forms are
//! thin specializations. The fast path (product fits in 128 bits, exponent in range, a
//! finite) makes the product an exact D128 and reuses add. The slow path keeps the
//! product as a wide U256, widens a to U256, aligns, adds and finalizes once, so the
//! whole fma rounds exactly once.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const add = @import("d128_arith_add.zig");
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

/// `d128_fma_rnd_ctxnull` is the general body; the `_tte` (bare), `_rnd`,
/// and `_ctx` forms are thin specializations.
pub fn d128_fma_rnd_ctxnull(x: D128, y: D128, av: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const prod = mul_256_128x128(x.ubdLo64, d.d128_hi49(x), y.ubdLo64, d.d128_hi49(y));
    const prodQExp = d.d128_qExp(x) + d.d128_qExp(y);
    const prodSignFlag = d.d128_signFlag(x) != d.d128_signFlag(y);
    // Fast path: product fits 128 bits, exponent in range, x, y and a finite.
    // x and y must be checked too: a special's qExp is an encoding code, and a
    // zero coefficient makes the product "fit", so the range test alone lets
    // Inf/NaN times a low-exponent zero through (CairoVectorsWorkOrder.md §3.2).
    if (((prod.dw3() | prod.dw2()) == 0) and (ushr_64_64(prod.dw1(), 48) == 0) and (prodQExp >= -6176) and (prodQExp <= 6111) and d.d128_isFIN(x) and d.d128_isFIN(y) and d.d128_isFIN(av)) {
        const product = D128.from_sign_qexp_coeff(prodSignFlag, prodQExp, U128{ .v = prod.lo() });
        return add.d128_add_rnd_ctxnull(product, av, rounding, ctxnull);
    }
    return fmaSlow_rnd_ctxnull(x, y, av, prod, rounding, ctxnull);
}

pub fn d128_fma_tte(x: D128, y: D128, a: D128) D128 {
    return d128_fma_rnd_ctxnull(x, y, a, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_fma_rnd(x: D128, y: D128, a: D128, rnd: Round) D128 {
    return d128_fma_rnd_ctxnull(x, y, a, rnd, null);
}
pub fn d128_fma_ctx(x: D128, y: D128, a: D128, ctx: *Context) D128 {
    return d128_fma_rnd_ctxnull(x, y, a, ctx.round, ctx);
}

fn fmaSlow_rnd_ctxnull(x: D128, y: D128, av: D128, prod: U256, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isNAN(x) or d.d128_isNAN(y) or d.d128_isNAN(av)) {
        return fmaNanOperand_ctxnull(x, y, av, ctxnull);
    }
    // a is INF (and not NaN).
    if (d.d128_isINF(av)) {
        if ((d.d128_isZER(x) and d.d128_isINF(y)) or (d.d128_isINF(x) and d.d128_isZER(y))) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .MUL_ZERO_BY_INFINITY, d.D128_QNAN0);
        }
        if (d.d128_isINF(x) or d.d128_isINF(y)) {
            const prodSign = d.d128_signFlag(x) != d.d128_signFlag(y);
            if (prodSign != d.d128_signFlag(av)) {
                return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .MAGNITUDE_SUBTRACTION_OF_INFINITIES, d.D128_QNAN0);
            }
        }
        return av;
    }
    // a is FIN past this point.
    if ((d.d128_isZER(x) and d.d128_isINF(y)) or (d.d128_isINF(x) and d.d128_isZER(y))) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .MUL_ZERO_BY_INFINITY, d.D128_QNAN0);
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
    const zeroSign = (rounding.code == Round.ROUND_TOWARD_NEGATIVE.code);
    const aCoeff128 = d.d128_u128(av);
    const aCoeff = U256.new(aCoeff128.dw0(), aCoeff128.dw1(), 0, 0);
    return addWideAndFinalize_rnd_ctxnull(prodSign, prodQ, prod, d.d128_signFlag(av), d.d128_qExp(av), aCoeff, zeroSign, rounding, ctxnull);
}

/// NaN propagation across three operands. sNaN priority: if any operand is
/// sNaN, signal invalid-op and pick an sNaN to quiet; otherwise pick the
/// first qNaN in (x, y, a) order. IEEE 754 also requires invalid-op to be
/// raised if the product would have been 0*INF, even when a NaN is being
/// propagated.
fn fmaNanOperand_ctxnull(x: D128, y: D128, a: D128, ctxnull: ?*Context) D128 {
    const hasSNAN = d.d128_isSNAN(x) or d.d128_isSNAN(y) or d.d128_isSNAN(a);

    var pickedNaN: D128 = undefined;
    if (hasSNAN) {
        pickedNaN = if (d.d128_isSNAN(x)) x else if (d.d128_isSNAN(y)) y else a;
    } else {
        pickedNaN = if (d.d128_isNAN(x)) x else if (d.d128_isNAN(y)) y else a;
    }

    const quieted = d.d128_quieted(pickedNaN);

    if (hasSNAN) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .SNAN_OPERAND, quieted);
    }
    const aIsTheOnlyNaN = !d.d128_isNAN(x) and !d.d128_isNAN(y) and d.d128_isNAN(a);
    if (aIsTheOnlyNaN) {
        if ((d.d128_isZER(x) and d.d128_isINF(y)) or (d.d128_isINF(x) and d.d128_isZER(y))) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .MUL_ZERO_BY_INFINITY, quieted);
        }
    }
    return quieted;
}

/// Product is zero (x or y is ZER, both finite). a is FIN. Determine the
/// signed-zero or scaled-FNZ result per IEEE 754.
fn fmaZeroProd_ctxnull(x: D128, y: D128, a: D128, rounding: Round, ctxnull: ?*Context) D128 {
    _ = ctxnull;
    const prodSign = d.d128_signFlag(x) != d.d128_signFlag(y);
    const prodQ = d.d128_qExp(x) + d.d128_qExp(y);

    if (d.d128_isZER(a)) {
        const fmaSign = if (prodSign == d.d128_signFlag(a)) prodSign else (rounding.code == Round.ROUND_TOWARD_NEGATIVE.code);
        return d.d128_zero(fmaSign, imin(prodQ, d.d128_qExp(a)));
    }
    if (prodQ < d.d128_qExp(a)) {
        return add.preferMinimumQExp_exact(a, prodQ);
    }
    return a;
}

/// Product is infinite. a is FIN. The product dominates; result is the
/// signed infinity.
fn fmaInfProdCtx(infSign: bool, a: D128) D128 {
    verify(!d.d128_isNAN(a) and d.d128_isFIN(a), "");
    return d.d128_infinity(infSign);
}

/// FNZ * FNZ + (signed zero). Result equals the product with preferred-
/// exponent rule: result qExp = min(prodQ, aQ) when achievable.
fn fmaFnzFnzZer_ctxnull(prodSign: bool, prodQ: i64, prod: U256, av: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const productD128 = finalize.finalize_256_ctxnull(prodSign, prodQ, prod, residue.RESIDUE_EXACT, rounding, ctxnull);
    if (d.d128_isFIN(productD128) and !d.d128_isZER(productD128)) {
        return add.preferMinimumQExp_exact(productD128, d.d128_qExp(av));
    }
    return productD128;
}

// FMA_EXACT_ALIGN_DIGITS is how far the larger-exponent operand may be scaled up so
// that alignment is exact. If scaling m by the whole exponent gap keeps it within
// this many digits, m is scaled all the way, nothing is shifted off n, and
// finalize_256 does the one and only divide. Any bound up to 76 is correct (both
// aligned operands are then below 10^76, so their sum is below 2*10^76 < 2^256);
// 69 covers the product's 68 digits plus one, and measured the same as 71.
// Past it, m is scaled only toward the 34-digit result precision and n is shifted
// right with a residue, which keeps the far-addend case on finalize's 128-bit path.
const FMA_EXACT_ALIGN_DIGITS: i64 = 69;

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

/// Like-sign path. Result magnitude is |m| + |n| >= |m|.
/// shiftLeft cap = max(0, targetDigits - m.digitLen()). Truncated bits of n
/// are at most half an ULP at qAlign, absorbed by residue.
fn addWideAndFinalizeLikeSign_rnd_ctxnull(sign: bool, mQ: i64, mCoeff: U256, nQ: i64, nCoeff: U256, rounding: Round, ctxnull: ?*Context) D128 {
    const qDelta = mQ - nQ;
    verify(qDelta >= 0, "");
    const mDigitLen = calc.digitLen_int_256(mCoeff.dw0(), mCoeff.dw1(), mCoeff.dw2(), mCoeff.dw3());
    var shiftLeft = qDelta;
    if (qDelta > FMA_EXACT_ALIGN_DIGITS - mDigitLen) {
        shiftLeft = imin(qDelta, imax(0, 34 - mDigitLen));
    }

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
    var shiftLeft = qDelta;
    if (qDelta > FMA_EXACT_ALIGN_DIGITS - mDigitLen) {
        const nDigitLen = calc.digitLen_int_256(nCoeff.dw0(), nCoeff.dw1(), nCoeff.dw2(), nCoeff.dw3());
        const maxCancellation = imin(mDigitLen, nDigitLen);
        const guardDigit: i64 = 1;
        shiftLeft = imin(qDelta, imax(0, 34 + maxCancellation + guardDigit - mDigitLen));
    }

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

// FMA value/flags coverage — single-rounding correctness, exact cancellation,
// the 0*inf / inf+(-inf) invalid dispatch, and the wide-product single-rounding
// path — is reconciled by the shared Rosetta corpus (dectest dqFMA + native
// fma / fma2). No standalone tuples here.
