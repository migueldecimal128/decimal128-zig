// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The rounding/packing heart: take a sign, exponent, coefficient and a residue
//! describing already-discarded digits, then round (per the rounding direction), handle
//! the overflow / underflow / subnormal regions, signal the IEEE 754 flags on a
//! (possibly null) context, and pack a canonical D128. finalize_128_ctxnull and
//! finalize_256_ctxnull are the general entries; finalizeAddSubFnz_128_ctxnull and
//! finalizeSwampedFnz_128_ctxnull are the FE fast-path entries with narrowed, provable
//! contracts.

const std = @import("std");
const nud = @import("d128_next_up_down.zig");
const d128mod = @import("d128.zig");
const D128 = d128mod.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const round_mod = @import("round.zig");
const Round = round_mod.Round;
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const div_pow10 = @import("div_pow10.zig");
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const tables = @import("../primitive/primitive_tables.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const arith = @import("../primitive/u128_arith.zig");
const U128 = @import("../primitive/u128.zig").U128;
const U256 = @import("../primitive/u256.zig").U256;
const verify = @import("../verify.zig").verify;

inline fn u128_one() U128 {
    return U128{ .v = 1 };
}
inline fn imax(a: i64, b: i64) i64 {
    return if (a > b) a else b;
}

pub fn finalize_128_ctxnull(sign: bool, qExpIn: i64, coeffIn: U128, residueIn: Residue, rounding: Round, ctxnull: ?*Context) D128 {
    // Step 1: fast path — EXACT residue and already in valid decimal128 range.
    if (residueIn == residue.RESIDUE_EXACT) {
        if (isCanonical34_128(qExpIn, coeffIn)) {
            return D128.from_sign_qexp_coeff(sign, qExpIn, coeffIn);
        }
        if (arith.isZero_bool_128(coeffIn.dw0(), coeffIn.dw1())) {
            return d128mod.d128_zero(sign, qExpIn);
        }
    }
    // Step 2: zero coefficient not caught by the fast path.
    if (arith.isZero_bool_128(coeffIn.dw0(), coeffIn.dw1())) {
        return finalizeZero_ctxnull(sign, qExpIn, residueIn, rounding, ctxnull);
    }
    return finalize_128_nonTrivial_ctxnull(sign, qExpIn, coeffIn, residueIn, rounding, ctxnull);
}

/// Specialized finalize entry point for the unaligned add/subtract paths.
///
/// Contract (provable at the call sites, never fires the verifies):
///   qExp >= -6176  AND  coeff < 10^35.  coeff may be zero (subtract cancellation).
/// In the unaligned helpers qAlign = mQ - shift with shift <= qDelta, so
/// qAlign >= the smaller operand's exponent >= -6176; and the coefficient is a
/// sum/difference of <=34-digit values plus at most one guard digit, so < 10^35
/// (=> at most one divide-by-10 of precision trimming).
///
/// Because the contract is narrowed and provable, this skips the general
/// finalizer's underflow/subnormal diversion and full digit-length scan.
pub fn finalizeAddSubFnz_128_ctxnull(sign: bool, qExpIn: i64, coeffIn: U128, residueIn: Residue, rounding: Round, ctxnull: ?*Context) D128 {
    // Contract: qExp >= -6176 and coeff < 10^35. coeff may be zero (cancellation).
    verify(qExpIn >= -6176, "");
    verify(tables.cmp_int_128x128_pow10(coeffIn.dw0(), coeffIn.dw1(), 35) < 0, "");
    if (arith.isZero_bool_128(coeffIn.dw0(), coeffIn.dw1())) {
        return finalizeZero_ctxnull(sign, qExpIn, residueIn, rounding, ctxnull);
    }
    var coeff0 = coeffIn.dw0();
    var coeff1 = coeffIn.dw1();
    var res = residueIn;
    var qExp = qExpIn;
    // At most one decade over precision: a single 10^34 compare + divide-by-10.
    if (tables.cmp_int_128x128_pow10(coeff0, coeff1, 34) >= 0) {
        const qr = div_pow10.div_128_pow10_q128res(U128{ .v = coeffIn.v }, 1);
        coeff0 = qr.quotDw0;
        coeff1 = qr.quotDw1;
        res = residue.residueMerge(qr.residue, res);
        qExp += 1;
    }
    return roundAndPack_128_ctxnull(sign, qExp, coeff0, coeff1, res, rounding, ctxnull);
}

/// Further-specialized entry for the Fully/Borderline Swamped add and subtract
/// cases, where the smaller operand lies at or below the result's least-
/// significant digit and so contributes only a sub-ULP residue. The caller
/// guarantees a narrower contract still:
///
/// - coeff != 0 and coeff < 10^34 (the larger operand filled to <= 34 digits;
///   no precision trim is ever needed)
/// - qExp in [-6176, 6111]
/// - residue != RESIDUE_EXACT (a swamped operand is always inexact)
///
/// This collapses finalize to: round, pack, and signal inexact -- skipping the
/// 10^34 trim compare and the general round/pack machinery. The lone non-trivial
/// case is a round-up that rolls 10^34-1 over the decade at the max exponent.
/// (Add passes LT_HALF; subtract passes the borrow-inverted residue. The subtract
/// caller pre-screens out coeff == 10^33, whose borrow would need the guard digit.)
pub fn finalizeSwampedFnz_128_ctxnull(sign: bool, qExpIn: i64, coeffIn: U128, residueIn: Residue, rounding: Round, ctxnull: ?*Context) D128 {
    // Contract: coeff != 0, coeff < 10^34, qExp in [-6176,6111], residue != EXACT.
    verify((qExpIn >= -6176) and (qExpIn <= 6111), "");
    verify(!arith.isZero_bool_128(coeffIn.dw0(), coeffIn.dw1()), "");
    verify(tables.cmp_int_128x128_pow10(coeffIn.dw0(), coeffIn.dw1(), 34) < 0, "");
    verify(residueIn != residue.RESIDUE_EXACT, "");
    var coeff0 = coeffIn.dw0();
    var coeff1 = coeffIn.dw1();
    var qExp = qExpIn;
    const isOdd = (coeff0 & 1) != 0;
    if (round_mod.needsRoundUp(rounding, sign, isOdd, residueIn)) {
        const incremented = arith.add_128_128x128(coeff0, coeff1, 1, 0);
        coeff0 = incremented.dw0();
        coeff1 = incremented.dw1();
        if (tables.cmp_int_128x128_pow10(coeff0, coeff1, 34) == 0) { // rolled over the decade
            coeff0 = tables.pow10_128_dw0(33);
            coeff1 = tables.pow10_128_dw1(33);
            qExp += 1;
            if (qExp > 6111) {
                return finalizeOverflow_ctxnull(sign, rounding, ctxnull);
            }
        }
    }
    const z = d128mod.decimalFNZ_64x64(sign, qExp, coeff0, coeff1);
    // The residue is never exact, so the result is always inexact.
    if (ctxnull) |c| {
        return ctx_mod.ctxSignalInexact_ctxnull(c, z);
    }
    return z;
}

pub fn finalize_128_quiet(sign: bool, qExpIn: i64, coeffIn: U128, residueIn: Residue) D128 {
    if (residueIn == residue.RESIDUE_EXACT) {
        if (isCanonical34_128(qExpIn, coeffIn)) {
            return D128.from_sign_qexp_coeff(sign, qExpIn, coeffIn);
        }
        if (arith.isZero_bool_128(coeffIn.dw0(), coeffIn.dw1())) {
            return d128mod.d128_zero(sign, qExpIn);
        }
    }
    if (arith.isZero_bool_128(coeffIn.dw0(), coeffIn.dw1())) {
        return finalizeZero_quiet(sign, qExpIn, residueIn);
    }
    return finalize_128_nonTrivial_ctxnull(sign, qExpIn, coeffIn, residueIn, Round.ROUND_TIES_TO_EVEN, null);
}

fn finalize_128_nonTrivial_ctxnull(sign: bool, qExpIn: i64, coeffIn: U128, residueIn: Residue, rounding: Round, ctxnull: ?*Context) D128 {
    // Step 4: underflow — divert iff range truncation exceeds precision truncation.
    const rangeTruncationNeeded = -6176 - qExpIn;
    const precisionTruncationNeeded = imax(calc.digitLen_int_128(coeffIn.dw0(), coeffIn.dw1()) - 34, 0);
    if (rangeTruncationNeeded > precisionTruncationNeeded) {
        return finalizeUnderflowRegion_128_ctxnull(sign, qExpIn, coeffIn, residueIn, rounding, ctxnull);
    }

    // Step 5: normalize to <= precision, accumulating residue.
    var totalResidue = residueIn;
    var coeff0 = coeffIn.dw0();
    var coeff1 = coeffIn.dw1();
    var qExp = qExpIn;
    if (precisionTruncationNeeded > 0) {
        const qr = div_pow10.div_128_pow10_q128res(coeffIn, precisionTruncationNeeded);
        coeff0 = qr.quotDw0;
        coeff1 = qr.quotDw1;
        totalResidue = residue.residueMerge(qr.residue, totalResidue);
        qExp += precisionTruncationNeeded;
        verify(calc.digitLen_int_128(coeff0, coeff1) == 34, "");
    }
    verify(calc.digitLen_int_128(coeff0, coeff1) <= 34, "");
    return roundAndPack_128_ctxnull(sign, qExp, coeff0, coeff1, totalResidue, rounding, ctxnull);
}

fn finalizeZero_ctxnull(sign: bool, qExp: i64, res: Residue, rounding: Round, ctxnull: ?*Context) D128 {
    verify(qExp <= 6111, "");
    var z: D128 = undefined;
    const isOdd = false;
    if ((res != residue.RESIDUE_EXACT) and round_mod.needsRoundUp(rounding, sign, isOdd, res)) {
        if (qExp < -6176) {
            return finalizeUnderflowRegion_128_ctxnull(sign, qExp, u128_one(), res, rounding, ctxnull);
        } else {
            z = d128mod.decimalFNZ_64x64(sign, qExp, 1, 0);
        }
    } else {
        z = d128mod.d128_zero(sign, qExp);
    }
    if ((res != residue.RESIDUE_EXACT) and (ctxnull != null)) {
        return ctx_mod.ctxSignalInexact_ctxnull(ctxnull.?, z);
    }
    return z;
}

/// Overflow saturation, shared with the arithmetic cores: the infinity of the
/// given sign, or the largest finite magnitude when the rounding direction does
/// not overflow to infinity. Signals overflow and inexact when ctxnull is
/// non-nil.
pub fn finalizeOverflow_ctxnull(sign: bool, rounding: Round, ctxnull: ?*Context) D128 {
    var z: D128 = undefined;
    if (round_mod.roundingOverflowsToInfinity(rounding, sign)) {
        z = d128mod.d128_infinity(sign);
    } else {
        z = nud.maxFiniteMagnitude(sign);
    }
    if (ctxnull) |c| {
        return ctx_mod.ctxSignalInexactOverflow_ctxnull(c, z);
    }
    return z;
}

fn finalizeUnderflowRegion_128_ctxnull(sign: bool, qExp: i64, coeff: U128, res: Residue, rounding: Round, ctxnull: ?*Context) D128 {
    verify(qExp < -6176, "");
    const truncationNeeded = -6176 - qExp;
    const digitLen = calc.digitLen_int_128(coeff.dw0(), coeff.dw1());
    if (truncationNeeded > digitLen) {
        return finalizeUnderflowFullySwamped(sign, rounding, ctxnull);
    }
    if (truncationNeeded == digitLen) {
        const scaleResidue = residue.residueFromDecadeWithDigitLen_128(coeff.dw0(), coeff.dw1(), digitLen);
        const totalResidue = residue.residueMerge(scaleResidue, res);
        return finalizeUnderflowExactBoundary_ctxnull(sign, totalResidue, rounding, ctxnull);
    }
    verify((truncationNeeded > 0) and (truncationNeeded < digitLen), "");
    const qr = div_pow10.div_128_pow10_q128res(coeff, truncationNeeded);
    const totalResidue = residue.residueMerge(qr.residue, res);
    return finalizeSubnormal_ctxnull(sign, qr.quotDw0, qr.quotDw1, totalResidue, rounding, ctxnull);
}

fn finalizeUnderflowRegion_256_ctxnull(sign: bool, qExp: i64, u256v: U256, res: Residue, rounding: Round, ctxnull: ?*Context) D128 {
    verify(qExp < -6176, "");
    const truncationNeeded = -6176 - qExp;
    const digitLen = calc.digitLen_int_256(u256v.dw0(), u256v.dw1(), u256v.dw2(), u256v.dw3());
    if (truncationNeeded > digitLen) {
        return finalizeUnderflowFullySwamped(sign, rounding, ctxnull);
    }
    if (truncationNeeded == digitLen) {
        const scaleResidue = residue.residueFromDecadeWithDigitLen_256(u256v, digitLen);
        const totalResidue = residue.residueMerge(scaleResidue, res);
        return finalizeUnderflowExactBoundary_ctxnull(sign, totalResidue, rounding, ctxnull);
    }
    verify((truncationNeeded > 0) and (truncationNeeded < digitLen), "");
    const qr = div_pow10.div_256_pow10_q128res(u256v, truncationNeeded);
    const totalResidue = residue.residueMerge(qr.residue, res);
    return finalizeSubnormal_ctxnull(sign, qr.quotDw0, qr.quotDw1, totalResidue, rounding, ctxnull);
}

pub fn finalizeUnderflowFullySwamped(sign: bool, rounding: Round, ctxnull: ?*Context) D128 {
    var z: D128 = undefined;
    if (round_mod.roundingUnderflowsToZero(rounding, sign)) {
        z = d128mod.d128_zero(sign, -6176);
    } else {
        z = nud.minFiniteMagnitude(sign);
    }
    if (ctxnull) |c| {
        return ctx_mod.ctxSignalInexactUnderflow_ctxnull(c, z);
    }
    return z;
}

fn finalizeUnderflowExactBoundary_ctxnull(sign: bool, res: Residue, rounding: Round, ctxnull: ?*Context) D128 {
    var z: D128 = undefined;
    const isOdd = false;
    if (round_mod.needsRoundUp(rounding, sign, isOdd, res)) {
        z = nud.minFiniteMagnitude(sign);
    } else {
        z = d128mod.d128_zero(sign, -6176);
    }
    if (ctxnull) |c| {
        return ctx_mod.ctxSignalInexactUnderflow_ctxnull(c, z);
    }
    return z;
}

fn finalizeSubnormal_ctxnull(sign: bool, coeffDw0: i64, coeffDw1: i64, res: Residue, rounding: Round, ctxnull: ?*Context) D128 {
    verify(calc.digitLen_int_128(coeffDw0, coeffDw1) <= 34, "");
    var coeffT0 = coeffDw0;
    var coeffT1 = coeffDw1;
    var qExpT: i64 = -6176;

    const isOdd = (coeffT0 & 1) != 0;
    if ((res != residue.RESIDUE_EXACT) and round_mod.needsRoundUp(rounding, sign, isOdd, res)) {
        const rounded = arith.add_128_128x128(coeffT0, coeffT1, 1, 0);
        coeffT0 = rounded.dw0();
        coeffT1 = rounded.dw1();
        verify(tables.cmp_int_128x128_pow10(coeffT0, coeffT1, 34) <= 0, "");
        if (tables.cmp_int_128x128_pow10(coeffT0, coeffT1, 34) == 0) {
            coeffT0 = tables.pow10_128_dw0(33);
            coeffT1 = tables.pow10_128_dw1(33);
            qExpT += 1;
        }
    }
    const z = d128mod.decimalFNZ_64x64(sign, qExpT, coeffT0, coeffT1);
    // IEEE 754 7.5: an exact rounded result does not raise underflow.
    if ((res != residue.RESIDUE_EXACT) and (ctxnull != null)) {
        return ctx_mod.ctxSignalInexactUnderflow_ctxnull(ctxnull.?, z);
    }
    return z;
}

fn roundAndPack_128_ctxnull(sign: bool, qExpIn: i64, coeffDw0: i64, coeffDw1: i64, totalResidue: Residue, rounding: Round, ctxnull: ?*Context) D128 {
    var qExp = qExpIn;
    var coeff0 = coeffDw0;
    var coeff1 = coeffDw1;
    verify(calc.digitLen_int_128(coeff0, coeff1) <= 34, "");
    // Step 6: rounding.
    const applyRounding = totalResidue != residue.RESIDUE_EXACT;
    const isOdd = (coeff0 & 1) != 0;
    if (applyRounding and round_mod.needsRoundUp(rounding, sign, isOdd, totalResidue)) {
        const incremented = arith.add_128_128x128(coeff0, coeff1, 1, 0);
        coeff0 = incremented.dw0();
        coeff1 = incremented.dw1();
        // Step 6.2: rollover.
        if (tables.cmp_int_128x128_pow10(coeff0, coeff1, 34) == 0) {
            coeff0 = tables.pow10_128_dw0(33);
            coeff1 = tables.pow10_128_dw1(33);
            qExp += 1;
        }
    }

    // Step 7: check final bounds.
    verify(qExp >= -6176, "");
    verify(calc.digitLen_int_128(coeff0, coeff1) <= 34, "");
    if (qExp > 6111) {
        const qExcess = qExp - 6111;
        if (calc.digitLen_int_128(coeff0, coeff1) + qExcess <= 34) {
            return finalizeClamping_128(sign, coeff0, coeff1, qExp);
        } else {
            return finalizeOverflow_ctxnull(sign, rounding, ctxnull);
        }
    }
    const z = d128mod.decimalFNZ_64x64(sign, qExp, coeff0, coeff1);
    if ((applyRounding) and (ctxnull != null)) {
        return ctx_mod.ctxSignalInexact_ctxnull(ctxnull.?, z);
    }
    return z;
}

/// Whether (qExp, coeff) is already a canonical decimal128: coeff < 10^34 and
/// qExp in range.
pub fn isCanonical34_128(qExp: i64, coeff: U128) bool {
    return tables.isLt_pow10_34_bool_128(coeff.dw0(), coeff.dw1()) and (qExp >= -6176) and (qExp <= 6111);
}

fn finalizeClamping_128(sign: bool, coeffDw0: i64, coeffDw1: i64, qExp: i64) D128 {
    const qExcess = qExp - 6111;
    verify((qExcess > 0) and (qExcess <= 34 - calc.digitLen_int_128(coeffDw0, coeffDw1)), "");
    const coeffScaled = mulPow10_128_128(coeffDw0, coeffDw1, qExcess);
    verify(calc.digitLen_int_128(coeffScaled.dw0(), coeffScaled.dw1()) <= 34, "");
    // Successful clamping does not signal — the value is numerically equal.
    return d128mod.decimalFNZ_64x64(sign, 6111, coeffScaled.dw0(), coeffScaled.dw1());
}

// MARK: - 256-bit finalize (wide products)

/// Finalizes a 256-bit wide product (multiply, fma): the 128-bit finalizer when
/// the high half is zero, else the full-width path.
pub fn finalize_256_ctxnull(sign: bool, qExpIn: i64, u256In: U256, residueIn: Residue, rounding: Round, ctxnull: ?*Context) D128 {
    if (arith.isZero_bool_128(u256In.dw2(), u256In.dw3())) { // hi half zero
        return finalize_128_ctxnull(sign, qExpIn, U128{ .v = u256In.lo() }, residueIn, rounding, ctxnull);
    }
    return finalizeFullWidth_256_ctxnull(sign, qExpIn, u256In, residueIn, rounding, ctxnull);
}

fn finalizeFullWidth_256_ctxnull(sign: bool, qExpIn: i64, u256In: U256, residueIn: Residue, rounding: Round, ctxnull: ?*Context) D128 {
    verify(!arith.isZero_bool_128(u256In.dw2(), u256In.dw3()), "");

    // Step 4: underflow — divert iff range truncation exceeds precision.
    const rangeTruncationNeeded = -6176 - qExpIn;
    const precisionTruncationNeeded = imax(calc.digitLen_int_256(u256In.dw0(), u256In.dw1(), u256In.dw2(), u256In.dw3()) - 34, 0);
    if (rangeTruncationNeeded > precisionTruncationNeeded) {
        return finalizeUnderflowRegion_256_ctxnull(sign, qExpIn, u256In, residueIn, rounding, ctxnull);
    }

    // Step 5: normalize to <= precision. 129+ bit values have >= 39 digits.
    verify(precisionTruncationNeeded >= 5, "");
    // The reduced coefficient is exactly 34 digits (asserted below) ⇒ fits 128 bits,
    // so use the single-shot recipmul q128res (matches rust finalize.rs:489) instead of
    // the multi-chunk Barrett q256res loop — the wide-mul (XP) hot path (was ~2× slower).
    const qr = div_pow10.div_256_pow10_q128res(u256In, precisionTruncationNeeded);
    const totalResidue = residue.residueMerge(qr.residue, residueIn);
    const qExp = qExpIn + precisionTruncationNeeded;
    verify(calc.digitLen_int_128(qr.quotDw0, qr.quotDw1) == 34, "");
    return roundAndPack_128_ctxnull(sign, qExp, qr.quotDw0, qr.quotDw1, totalResidue, rounding, ctxnull);
}

fn finalizeZero_quiet(sign: bool, qExp: i64, res: Residue) D128 {
    verify(qExp <= 6111, "");
    if (res != residue.RESIDUE_GT_HALF) {
        return d128mod.d128_zero(sign, qExp);
    }
    if (qExp >= -6176) {
        return D128.from_sign_qexp_coeff(sign, qExp, u128_one());
    }
    return finalizeUnderflowRegion_128_ctxnull(sign, qExp, u128_one(), res, Round.ROUND_TIES_TO_EVEN, null);
}

// MARK: - Tests

const Flags = @import("flags.zig").Flags;
