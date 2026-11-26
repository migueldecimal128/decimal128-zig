//! IEEE 754 add. `d128_add_rnd_ctxnull` is the general body; the `_tte` (bare), `_rnd`,
//! and `_ctx` forms are thin specializations of it (rounding/ctx folded in). Its fast
//! entry returns directly, with no rounding and no flags, for the same sign, the same
//! exponent and coefficients that each fit in 64 bits; every other case tail-calls
//! the out-of-line `d128_add_slow_rnd_ctxnull`. Subtract reaches the shared
//! `addFnzFnz_rnd_ctxnull` for its aligned magnitude-add subcase.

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
const addsub256 = @import("../primitive/u256_addsub.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const ushr_64_64 = @import("../primitive/tier0.zig").ushr_64_64;
const U128 = @import("../primitive/u128.zig").U128;
const verify = @import("../verify.zig").verify;
const sub = @import("d128_arith_sub.zig");

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}
inline fn imax(a: i64, b: i64) i64 {
    return if (a > b) a else b;
}

// MARK: - Add

pub inline fn d128_add_tte(x: D128, y: D128) D128 {
    return d128_add_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}
pub inline fn d128_add_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_add_rnd_ctxnull(x, y, rnd, null);
}
pub inline fn d128_add_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_add_rnd_ctxnull(x, y, ctx.round, ctx);
}

// Fast entry: same sign and exponent, and both coefficients below 2^64,
// returns directly (no rounding, no flags). Every other case tail-calls the
// out-of-line d128_add_slow_rnd_ctxnull.
pub inline fn d128_add_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    // The slow entry is noinline; this body is an inline fn, so it inlines via
    // _tte/_rnd/_ctx into the operator.
    // One test: (xHi ^ yHi) | xHi << 15 == 0 holds exactly when the high words
    // are equal (same qExp and sign) and hold no coefficient bits, which also
    // excludes the non-finite values (their coefficient bits are set).
    if (((x.ubdHi64 ^ y.ubdHi64) | (x.ubdHi64 << 15)) == 0) {
        // The sum is below 2^65, so canonical; its carry goes into x's high
        // word, whose qExp and sign carry through unchanged.
        const sum = arith.add_128_128x128(x.ubdLo64, x.ubdHi64, y.ubdLo64, 0);
        return D128.new(sum.dw0(), sum.dw1());
    }
    return d128_add_slow_rnd_ctxnull(x, y, rounding, ctxnull);
}

// Slow entry: the non-finite, zero, and general finite-nonzero cases. Kept out
// of line so the fast entry stays small.
pub noinline fn d128_add_slow_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    // Aligned operands whose coefficients sum below 2^112, ahead of the cold
    // ladder. hi49Sum fitting in 48 bits proves BOTH operands finite (nonfinite
    // coefficients are >= 10^34, whose bit 48 is set). The same sign adds the
    // two-word coefficients; otherwise the signs differ and the magnitudes
    // subtract. Both coefficients are canonical and unscaled, so the
    // difference is < 10^34 and packs raw; swapped means |x| < |y|, and the
    // result takes the larger magnitude's sign. Mirror of the subtract slow
    // entry's first test.
    const xHi49 = d.d128_hi49(x);
    const yHi49 = d.d128_hi49(y);
    const hi49Sum = xHi49 + yHi49;
    if ((ushr_64_64(hi49Sum, 48) == 0) and (d.d128_qExp(x) == d.d128_qExp(y))) {
        if (d.d128_qExpAndSignBit(x) == d.d128_qExpAndSignBit(y)) {
            // Same sign, coefficients of up to 112 bits: the two-word sum.
            // hi49Sum < 2^48, so the sum never carries into the qExp field and
            // x's qExp and sign carry through in its high word.
            const sum = arith.add_128_128x128(x.ubdLo64, x.ubdHi64, y.ubdLo64, yHi49);
            return D128.new(sum.dw0(), sum.dw1());
        }
        verify(d.d128_signFlag(x) != d.d128_signFlag(y), "");
        const ds = addsub256.subAbs_d128swap_128x128(x.ubdLo64, xHi49, y.ubdLo64, yHi49);
        if (arith.isZero_bool_128(ds.diffDw0, ds.diffDw1)) {
            return d.d128_zero(rounding.code == Round.ROUND_TOWARD_NEGATIVE.code, d.d128_qExp(x));
        }
        const resultQExpAndSignBit = d.d128_qExpAndSignBit(x) ^ @as(i64, if (ds.swap) 1 else 0);
        return D128.from_qexpsign_coeff(resultQExpAndSignBit, arith.fromLoHi_128_64x64(ds.diffDw0, ds.diffDw1));
    }
    if (d.d128_isNonFinite(x) or d.d128_isNonFinite(y)) {
        return addNonFinite_rnd_ctxnull(x, y, ctxnull);
    }
    if (d.d128_isZER(x)) {
        if (d.d128_isZER(y)) {
            const resultSign = (d.d128_signFlag(x) and d.d128_signFlag(y)) or ((d.d128_signFlag(x) != d.d128_signFlag(y)) and (rounding.code == Round.ROUND_TOWARD_NEGATIVE.code));
            return d.d128_zero(resultSign, imin(d.d128_qExp(x), d.d128_qExp(y)));
        }
        return preferMinimumQExp_exact(y, d.d128_qExp(x));
    }
    if (d.d128_isZER(y)) {
        return preferMinimumQExp_exact(x, d.d128_qExp(y));
    }
    return addFnzFnz_rnd_ctxnull(x, y, rounding, ctxnull);
}

// Finite-nonzero + finite-nonzero add core: nearly aligned operands are
// aligned exactly, the rest go to the unaligned kernels. Subtract delegates
// here through subtract(x, y) = add(x, negate(y)), so it is module-internal
// rather than file-private.
pub noinline fn addFnzFnz_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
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
            const ds = addsub256.subAbs_d128swap_128x128(xCoeffAligned.dw0(), xCoeffAligned.dw1(), yCoeffAligned.dw0(), yCoeffAligned.dw1());
            if (arith.isZero_bool_128(ds.diffDw0, ds.diffDw1)) {
                return d.d128_zero(rounding.code == Round.ROUND_TOWARD_NEGATIVE.code, qAligned);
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
    // MQ FAST TAIL: gap fully absorbed into m's headroom (shiftRight == 0), so n
    // already sits at the result scale and, being the same sign, its coefficient
    // simply adds. The sum is EXACT: skip the div-by-zero and residue finalize.
    if (shiftRight == 0) {
        const nCoeff = d.d128_u128(n);
        const sum = arith.add_128_128x128(zCoeff.dw0(), zCoeff.dw1(), nCoeff.dw0(), nCoeff.dw1());
        if (tables.isLt_pow10_34_bool_128(sum.dw0(), sum.dw1())) {
            return D128.from_sign_qexp_coeff(d.d128_signFlag(m), qAlign, sum);
        }
        return finalize.finalize_128_ctxnull(d.d128_signFlag(m), qAlign, sum, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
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
        return sub.subMagUnalignedFnzFnz_rnd_ctxnull(d.d128_signFlag(x), x, y, rounding, ctxnull);
    } else if (cmp < 0) {
        return sub.subMagUnalignedFnzFnz_rnd_ctxnull(d.d128_signFlag(y), y, x, rounding, ctxnull);
    } else {
        return d.d128_zero(rounding.code == Round.ROUND_TOWARD_NEGATIVE.code, imin(d.d128_qExp(x), d.d128_qExp(y)));
    }
}

fn addNonFinite_rnd_ctxnull(x: D128, y: D128, ctxnull: ?*Context) D128 {
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    verify(d.d128_isINF(x) or d.d128_isINF(y), "");
    if (d.d128_isFIN(x)) {
        return y;
    }
    if (d.d128_isFIN(y)) {
        return x;
    }
    if (d.d128_signFlag(x) == d.d128_signFlag(y)) {
        return x;
    }
    return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .MAGNITUDE_SUBTRACTION_OF_INFINITIES, d.D128_QNAN0);
}

// MARK: - Shared helpers

/// Lowers x's exponent toward otherExp by scaling its coefficient up into the
/// free digits, exactly (the value is unchanged). Returns x unchanged when
/// there is no headroom or otherExp >= qExp(x). Shared with fma.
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

// MARK: - Tests

// Value/flags coverage for add/subtract (aligned, unaligned, swamped, and the
// non-finite dispatch) is exhaustively exercised by the shared Rosetta corpus
// (dectest dqAdd/dqSubtract + native add/subtract). No standalone tuples here.
