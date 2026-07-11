//! IEEE 754 decimal128 add / subtract. d128_*_rnd_ctxnull is the general body;
//! the _tte / _rnd / _ctx forms are thin specializations. The FNZ alignment
//! machinery folds the smaller operand's shifted-out digits into a residue, with
//! Fully/Borderline Swamped fast paths for the dominant far case.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const nc = @import("d128_non_computational.zig");
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const finalize = @import("finalize.zig");
const cmpMagFnzFnz = @import("d128_arith_compare.zig").cmpMagFnzFnz;
const div_pow10 = @import("div_pow10.zig");
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const tables = @import("../primitive/primitive_tables.zig");
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const arith = @import("../primitive/u128_arith.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const ushr_64_64 = @import("../primitive/tier0.zig").ushr_64_64;
const U128 = @import("../primitive/u128.zig").U128;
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

// MARK: - Add

pub fn d128_add_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const xHi49 = d.d128_hi49(x);
    const yHi49 = d.d128_hi49(y);
    const hi49Sum = xHi49 + yHi49;
    if ((ushr_64_64(hi49Sum, 48) == 0) and (d.d128_qExpAndSignBit(x) == d.d128_qExpAndSignBit(y))) {
        // Fast path: same sign and exponent, sum fits in 112 bits.
        const coeffSum = arith.add_128_128x128(x.ubdLo64, xHi49, y.ubdLo64, yHi49);
        return D128.from_qexpsign_coeff(d.d128_qExpAndSignBit(x), coeffSum);
    }
    if (d.d128_isNonFinite(x) or d.d128_isNonFinite(y)) {
        return addNonFinite_rnd_ctxnull(x, y, ctxnull);
    }
    if (d.d128_isZER(x)) {
        if (d.d128_isZER(y)) {
            const resultSign = (d.d128_signFlag(x) and d.d128_signFlag(y)) or ((d.d128_signFlag(x) != d.d128_signFlag(y)) and isTowardNeg(rounding));
            return d.d128_zero(resultSign, imin(d.d128_qExp(x), d.d128_qExp(y)));
        }
        return preferMinimumQExp_exact(y, d.d128_qExp(x));
    }
    if (d.d128_isZER(y)) {
        return preferMinimumQExp_exact(x, d.d128_qExp(y));
    }
    return addFnzFnz_rnd_ctxnull(x, y, rounding, ctxnull);
}

pub fn d128_add_tte(x: D128, y: D128) D128 {
    return d128_add_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_add_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_add_rnd_ctxnull(x, y, rnd, null);
}
pub fn d128_add_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_add_rnd_ctxnull(x, y, ctx.round, ctx);
}

fn addFnzFnz_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const qAligned = imin(d.d128_qExp(x), d.d128_qExp(y));
    const absXShift = d.d128_qExp(x) - qAligned; // one of these is zero
    const absYShift = d.d128_qExp(y) - qAligned;
    if (absXShift + absYShift <= 4) {
        // Exponents nearly aligned: align without overflowing 128 bits.
        const xCoeffAligned = if (absXShift == 0) d.d128_u128(x) else mulPow10_128_128(x.ubdLo64, d.d128_hi49(x), absXShift);
        const yCoeffAligned = if (absYShift == 0) d.d128_u128(y) else mulPow10_128_128(y.ubdLo64, d.d128_hi49(y), absYShift);

        var resultSign: bool = undefined;
        var resultCoeff: U128 = undefined;
        if (d.d128_signFlag(x) == d.d128_signFlag(y)) {
            resultSign = d.d128_signFlag(x);
            resultCoeff = arith.add_128_128x128(xCoeffAligned.dw0(), xCoeffAligned.dw1(), yCoeffAligned.dw0(), yCoeffAligned.dw1());
        } else {
            const ds = arith.subAbs_d128swap_128x128(xCoeffAligned.dw0(), xCoeffAligned.dw1(), yCoeffAligned.dw0(), yCoeffAligned.dw1());
            if (arith.isZero_bool_128(ds.diffDw0, ds.diffDw1)) {
                return d.d128_zero(isTowardNeg(rounding), qAligned);
            }
            resultSign = d.d128_signFlag(x) != ds.swap;
            resultCoeff = arith.fromLoHi_128_64x64(ds.diffDw0, ds.diffDw1);
        }
        if (tables.isLt_pow10_34_bool_128(resultCoeff.dw0(), resultCoeff.dw1())) {
            return D128.from_sign_qexp_coeff(resultSign, qAligned, resultCoeff);
        }
        return finalize.finalize_128_ctxnull(resultSign, qAligned, resultCoeff, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    if (d.d128_signFlag(x) == d.d128_signFlag(y)) {
        return addFnzFnzUnalignedLikeSign_rnd_ctxnull(x, y, rounding, ctxnull);
    } else {
        return addFnzFnzUnalignedUnlikeSign_rnd_ctxnull(x, y, rounding, ctxnull);
    }
}

// MARK: - Subtract

pub fn d128_subtract_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const xHi49 = d.d128_hi49(x);
    const yHi49 = d.d128_hi49(y);
    const hi49Sum = xHi49 + yHi49;
    if ((ushr_64_64(hi49Sum, 48) == 0) and (d.d128_qExp(x) == d.d128_qExp(y))) {
        if (d.d128_qExpAndSignBit(x) != d.d128_qExpAndSignBit(y)) {
            const coeffSum = arith.add_128_128x128(x.ubdLo64, xHi49, y.ubdLo64, yHi49);
            return D128.from_qexpsign_coeff(d.d128_qExpAndSignBit(x), coeffSum);
        }
        const ds = arith.subAbs_d128swap_128x128(x.ubdLo64, xHi49, y.ubdLo64, yHi49);
        if (!arith.isZero_bool_128(ds.diffDw0, ds.diffDw1)) {
            const resultQExpAndSignBit = d.d128_qExpAndSignBit(x) ^ @as(i64, if (ds.swap) 1 else 0);
            return D128.from_qexpsign_coeff(resultQExpAndSignBit, arith.fromLoHi_128_64x64(ds.diffDw0, ds.diffDw1));
        }
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    const yNeg = nc.d128_negate(y);
    if (d.d128_isNonFinite(x) or d.d128_isNonFinite(yNeg) or d.d128_isZER(x) or d.d128_isZER(yNeg)) {
        return d128_add_rnd_ctxnull(x, yNeg, rounding, ctxnull);
    }
    return addFnzFnz_rnd_ctxnull(x, yNeg, rounding, ctxnull);
}

pub fn d128_subtract_tte(x: D128, y: D128) D128 {
    return d128_subtract_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_subtract_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_subtract_rnd_ctxnull(x, y, rnd, null);
}
pub fn d128_subtract_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_subtract_rnd_ctxnull(x, y, ctx.round, ctx);
}

// MARK: - Unaligned helpers

fn addFnzFnzUnalignedLikeSign_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const xQ = d.d128_qExp(x);
    const yQ = d.d128_qExp(y);
    verify(xQ != yQ, "");
    verify(d.d128_signFlag(x) == d.d128_signFlag(y), "");

    var m: D128 = undefined;
    var n: D128 = undefined;
    var mQ: i64 = undefined;
    var nQ: i64 = undefined;
    if (xQ > yQ) {
        m = x;
        n = y;
        mQ = xQ;
        nQ = yQ;
    } else {
        m = y;
        n = x;
        mQ = yQ;
        nQ = xQ;
    }
    const mDigitLen = d.d128_digitLen(m);
    const qDelta = mQ - nQ;
    verify(qDelta > 0, "");
    const headroom = 34 - mDigitLen;
    const shiftLeft = imin(imax(headroom, 0), qDelta);
    var zCoeff = if (shiftLeft == 0) d.d128_u128(m) else mulPow10_128_128(m.ubdLo64, d.d128_hi49(m), shiftLeft);
    const qAlign = mQ - shiftLeft;
    const shiftRight = qAlign - nQ;
    // Fully Swamped fast path: n lies strictly below the result's LSD.
    if ((shiftRight >= 35) or (shiftRight > d.d128_digitLen(n))) {
        return finalize.finalizeSwampedFnz_128_ctxnull(d.d128_signFlag(m), qAlign, zCoeff, residue.RESIDUE_LT_HALF, rounding, ctxnull);
    }
    const qr = div_pow10.div_128_pow10_checked_q128res(d.d128_u128(n), shiftRight);
    zCoeff = arith.add_128_128x128(zCoeff.dw0(), zCoeff.dw1(), qr.quotDw0, qr.quotDw1);
    return finalize.finalizeAddSubFnz_128_ctxnull(d.d128_signFlag(m), qAlign, zCoeff, qr.residue, rounding, ctxnull);
}

fn addFnzFnzUnalignedUnlikeSign_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    verify(d.d128_qExp(x) != d.d128_qExp(y), "");
    verify(d.d128_signFlag(x) != d.d128_signFlag(y), "");
    const cmp = cmpMagFnzFnz(x, y);
    if (cmp > 0) {
        return subMagUnalignedFnzFnz_rnd_ctxnull(d.d128_signFlag(x), x, y, rounding, ctxnull);
    } else if (cmp < 0) {
        return subMagUnalignedFnzFnz_rnd_ctxnull(d.d128_signFlag(y), y, x, rounding, ctxnull);
    } else {
        return d.d128_zero(isTowardNeg(rounding), imin(d.d128_qExp(x), d.d128_qExp(y)));
    }
}

fn addNonFinite_rnd_ctxnull(x: D128, y: D128, ctxnull: ?*Context) D128 {
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    verify(d.d128_isINF(x) or d.d128_isINF(y), "");
    if (d.d128_isFIN(x)) return y;
    if (d.d128_isFIN(y)) return x;
    if (d.d128_signFlag(x) == d.d128_signFlag(y)) return x;
    return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .MAGNITUDE_SUBTRACTION_OF_INFINITIES);
}

// MARK: - Shared helpers

pub fn preferMinimumQExp_exact(x: D128, otherExp: i64) D128 {
    const xSign = d.d128_signFlag(x);
    const xQ = d.d128_qExp(x);
    const xCoeff = d.d128_u128(x);
    const delta = xQ - otherExp;
    if (delta <= 0) {
        return x;
    }
    const headroom = imax(0, 34 - d.d128_digitLen(x));
    if (headroom == 0) {
        return x;
    }
    const expRoom = xQ + 6176;
    const shiftLeft = imin(imin(headroom, delta), expRoom);
    const zCoeff = if (shiftLeft == 0) xCoeff else mulPow10_128_128(xCoeff.dw0(), xCoeff.dw1(), shiftLeft);
    const zQ = xQ - shiftLeft;
    verify(finalize.isCanonical34_128(zQ, zCoeff), "");
    return D128.from_sign_qexp_coeff(xSign, zQ, zCoeff);
}

fn subMagUnalignedFnzFnz_rnd_ctxnull(zSign: bool, m: D128, s: D128, rounding: Round, ctxnull: ?*Context) D128 {
    verify(d.d128_isFNZ(m) and d.d128_isFNZ(s), "");
    verify(d.d128_qExp(m) != d.d128_qExp(s), "");
    verify(cmpMagFnzFnz(m, s) > 0, "");
    const mQ = d.d128_qExp(m);
    const mCoeff = d.d128_u128(m);
    const mDigitLen = calc.digitLen_int_128(mCoeff.dw0(), mCoeff.dw1());
    const sQ = d.d128_qExp(s);
    const sCoeff = d.d128_u128(s);
    var sDigitLen: i64 = -1;
    const gap = mQ - sQ;
    if (gap < 0) {
        // |m| > |s| but qExp(m) < qExp(s): scale s up and subtract.
        const prod = mulPow10_128_128(sCoeff.dw0(), sCoeff.dw1(), -gap);
        const diff = arith.sub_128_128x128(mCoeff.dw0(), mCoeff.dw1(), prod.dw0(), prod.dw1());
        return finalize.finalize_128_ctxnull(zSign, mQ, diff, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    verify(mDigitLen <= 34, "");

    // Fully + Borderline Swamped fast path, at 34-digit (headroom) scale.
    const headroom = 34 - mDigitLen;
    const shiftM34 = imin(gap, headroom);
    const qAlign34 = mQ - shiftM34;
    const shiftS34 = qAlign34 - sQ;
    var isSwamped = (shiftS34 >= 35);
    if (!isSwamped) {
        sDigitLen = calc.digitLen_int_128(sCoeff.dw0(), sCoeff.dw1());
        isSwamped = (shiftS34 >= sDigitLen);
    }
    if (isSwamped) {
        const mScaled = if (shiftM34 == 0) mCoeff else mulPow10_128_128(mCoeff.dw0(), mCoeff.dw1(), shiftM34);
        if (tables.cmp_int_128x128_pow10(mScaled.dw0(), mScaled.dw1(), 33) != 0) { // not 10^33
            var raw: Residue = undefined;
            if ((shiftS34 >= 35) or (shiftS34 > sDigitLen)) {
                raw = residue.RESIDUE_LT_HALF;
            } else {
                raw = residue.residueFromDecadeWithDigitLen_128(sCoeff.dw0(), sCoeff.dw1(), sDigitLen);
            }
            const z = arith.sub_128_128x128(mScaled.dw0(), mScaled.dw1(), 1, 0);
            return finalize.finalizeSwampedFnz_128_ctxnull(zSign, qAlign34, z, residue.residueSubtractionInverse(raw), rounding, ctxnull);
        }
        // mScaled == 10^33: fall through to the guard path.
    }

    // Power-of-ten swamped (the 10^33 exception) and partial overlap: keep the guard.
    const headroomWithGuard = 1 + headroom;
    const shiftMLeft = imin(gap, headroomWithGuard);

    const qAlign = mQ - shiftMLeft;
    const shiftSRight = qAlign - sQ;
    verify(shiftSRight >= 0, "");

    var zCoeff = mulPow10_128_128(mCoeff.dw0(), mCoeff.dw1(), shiftMLeft);
    if (sDigitLen == -1) {
        sDigitLen = calc.digitLen_int_128(sCoeff.dw0(), sCoeff.dw1());
    }
    // Fully Swamped fast path (at guard scale).
    if (shiftSRight > sDigitLen) {
        const z = arith.sub_128_128x128(zCoeff.dw0(), zCoeff.dw1(), 1, 0);
        return finalize.finalizeAddSubFnz_128_ctxnull(zSign, qAlign, z, residue.residueSubtractionInverse(residue.RESIDUE_LT_HALF), rounding, ctxnull);
    }
    const qr = div_pow10.div_128_pow10_checked_q128res(sCoeff, shiftSRight);
    const rawResidue = qr.residue;
    zCoeff = arith.sub_128_128x128(zCoeff.dw0(), zCoeff.dw1(), qr.quotDw0, qr.quotDw1);
    var res: Residue = undefined;
    if (rawResidue == residue.RESIDUE_EXACT) {
        res = residue.RESIDUE_EXACT;
    } else {
        res = residue.residueSubtractionInverse(rawResidue);
        zCoeff = arith.sub_128_128x128(zCoeff.dw0(), zCoeff.dw1(), 1, 0);
    }
    return finalize.finalizeAddSubFnz_128_ctxnull(zSign, qAlign, zCoeff, res, rounding, ctxnull);
}

// MARK: - Tests

const expect = std.testing.expect;

fn eq(dd: D128, sign: bool, qExp: i64, coeff: u128) bool {
    return (d.d128_isNegative(dd) == sign) and (d.d128_qExp(dd) == qExp) and (d.d128_u128(dd).v == coeff);
}

test "aligned add fast path" {
    // 12e0 + 34e0 = 46e0 (same exp+sign fast path).
    try expect(eq(d128_add_tte(d.decimalFNZ_64x64(false, 0, 12, 0), d.decimalFNZ_64x64(false, 0, 34, 0)), false, 0, 46));
}

test "add with zero prefers minimum exponent" {
    // 5e2 + 0e-1 → 5e2 pushed toward e-1 exactly = 50000e-2? preferMinimumQExp.
    const r = d128_add_tte(d.decimalFNZ_64x64(false, 2, 5, 0), d.d128_zero(false, -1));
    try expect(d.d128_u128(r).v == 5000 and d.d128_qExp(r) == -1); // 500 at e-1 with headroom
}

test "unaligned add and subtract" {
    // 100 + 2.5 = 102.5.
    try expect(eq(d128_add_tte(d.decimalFNZ_64x64(false, 2, 1, 0), d.decimalFNZ_64x64(false, -1, 25, 0)), false, -1, 1025));
    // 1 - 0.001 = 0.999.
    try expect(eq(d128_subtract_tte(d.decimalFNZ_64x64(false, 0, 1, 0), d.decimalFNZ_64x64(false, -3, 1, 0)), false, -3, 999));
    // opposite-sign cancellation.
    try expect(d.d128_isZER(d128_add_tte(d.decimalFNZ_64x64(false, 0, 7, 0), d.decimalFNZ_64x64(true, 0, 7, 0))));
}

test "add/subtract with infinities and NaN" {
    // inf + (-inf) = NaN.
    try expect(d.d128_isQNAN(d128_add_tte(d.D128_POS_INFINITY, d.D128_NEG_INFINITY)));
    // inf + 3 = inf.
    try expect(d.d128_isINF(d128_add_tte(d.D128_POS_INFINITY, d.decimalFNZ_64x64(false, 0, 3, 0))));
    // 5 - NaN = NaN.
    try expect(d.d128_isNAN(d128_subtract_tte(d.decimalFNZ_64x64(false, 0, 5, 0), d.D128_QNAN0)));
}

test "swamped far addition" {
    // 1 + 1e-40: tiny operand fully swamped → result ~1 (34 digits), inexact.
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    const r = d128_add_ctx(d.decimalFNZ_64x64(false, 0, 1, 0), d.decimalFNZ_64x64(false, -40, 1, 0), &ctx);
    try expect(d.d128_sciExp(r) == 0 and ctx.isSet(.INEXACT));
}
