// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 5.3.1 nextUp / nextDown, plus the extreme finite-magnitude
//! factories (maxFiniteMagnitude, minFiniteMagnitude). nextUp / nextDown return the
//! immediately-larger / immediately-smaller representable value. The two are duals:
//! nextDown(x) == -nextUp(-x). For finite values, the operation walks one ulp in the
//! chosen direction. To handle decade boundaries cleanly (so that nextUp(0.99999...) ->
//! 1.00000... in the natural cohort), the coefficient is first promoted to full
//! precision (34 digits) by absorbing headroom from the representation, then the +-1
//! step is applied. Carry across a decade boundary increments the exponent; underflow
//! below the smallest subnormal collapses to zero or saturates depending on direction.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const finalize = @import("finalize.zig");
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const tables = @import("../primitive/primitive_tables.zig");
const arith = @import("../primitive/u128_arith.zig");
const verify = @import("../verify.zig").verify;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}

/// The largest finite magnitude, (10^34 - 1) * 10^6111, with the given sign
/// (also finalize's overflow saturation value).
pub fn maxFiniteMagnitude(sign: bool) D128 {
    const coeff = arith.sub_128_128x128(tables.pow10_128_dw0(34), tables.pow10_128_dw1(34), 1, 0);
    return d.decimalFNZ_128(sign, 6111, coeff);
}

/// The smallest finite (subnormal) magnitude, 1 * 10^-6176, with the given
/// sign.
pub fn minFiniteMagnitude(sign: bool) D128 {
    return d.decimalFNZ_64x64(sign, -6176, 1, 0);
}

/// Returns the smallest representable value greater than `x`.
/// IEEE 754-2019 Section 5.3.1 `nextUp`.
///
/// - For finite values, walks one ulp toward +inf.
/// - `+inf` returns `+inf`; `-inf` returns the most-negative finite.
/// - `+0` and `-0` return the smallest positive subnormal.
/// - A quiet NaN is returned unchanged.
/// - A signaling NaN is quieted; under a context, `invalidOperation`
///   is signaled. Under Quiet (`ctx == nil`), no flag is raised.
pub fn d128_nextUp_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return nextUpOrDown_ctxnull(x, true, ctxnull);
}

/// Returns the largest representable value smaller than `x`.
/// IEEE 754-2019 Section 5.3.1 `nextDown`.
///
/// - For finite values, walks one ulp toward -inf.
/// - `-inf` returns `-inf`; `+inf` returns the most-positive finite.
/// - `+0` and `-0` return the smallest negative subnormal magnitude.
/// - A quiet NaN is returned unchanged.
/// - A signaling NaN is quieted; under a context, `invalidOperation`
///   is signaled. Under Quiet (`ctx == nil`), no flag is raised.
pub fn d128_nextDown_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return nextUpOrDown_ctxnull(x, false, ctxnull);
}

fn nextUpOrDown_ctxnull(x: D128, isUp: bool, ctxnull: ?*Context) D128 {
    const signX = d.d128_signFlag(x);
    if (d.d128_isFinite(x)) {
        if (d.d128_isZero(x)) {
            return minFiniteMagnitude(!isUp);
        }
        if (signX == isUp) {
            return nextFnzTowardZero(x);
        }
        return nextFnzAwayFromZero(x);
    }
    if (d.d128_isInfinite(x)) {
        if (signX == isUp) {
            return maxFiniteMagnitude(signX);
        }
        return x;
    }
    verify(d.d128_isNaN(x), "");
    if (d.d128_isQuietNaN(x)) {
        return x;
    }
    if (ctxnull) |c| {
        return ctx_mod.ctxSignalSNanOperandFound_ctxnull(c, x);
    }
    return ctx_mod.signalSNanOperandFound_quiet(x);
}

/// Walk one ulp away from zero (increase magnitude).
fn nextFnzAwayFromZero(x: D128) D128 {
    verify(d.d128_isFiniteNonzero(x), "");
    const signX = d.d128_signFlag(x);
    var qExp = d.d128_qExp(x);
    var coeff = d.d128_u128(x);

    const headroom = imin(34 - d.d128_digitLen(x), qExp + 6176);
    if (headroom > 0) {
        coeff = mulPow10_128_128(coeff.dw0(), coeff.dw1(), headroom);
        qExp -= headroom;
    }

    coeff = arith.add_128_128x128(coeff.dw0(), coeff.dw1(), 1, 0);

    if (tables.cmp_int_128x128_pow10(coeff.dw0(), coeff.dw1(), 34) == 0) {
        coeff = arith.fromLoHi_128_64x64(tables.pow10_128_dw0(33), tables.pow10_128_dw1(33));
        qExp += 1;
        if (qExp > 6111) {
            return d.d128_infinity(signX);
        }
    }
    return d.decimalFNZ_128(signX, qExp, coeff);
}

/// Walk one ulp toward zero (decrease magnitude).
fn nextFnzTowardZero(x: D128) D128 {
    verify(d.d128_isFiniteNonzero(x), "");
    const signX = d.d128_signFlag(x);
    var qExp = d.d128_qExp(x);
    var coeff = d.d128_u128(x);

    const headroom = imin(34 - d.d128_digitLen(x), qExp + 6176);
    if (headroom > 0) {
        coeff = mulPow10_128_128(coeff.dw0(), coeff.dw1(), headroom);
        qExp -= headroom;
    }

    if ((tables.cmp_int_128x128_pow10(coeff.dw0(), coeff.dw1(), 33) == 0) and (qExp > -6176)) {
        coeff = arith.fromLoHi_128_64x64(tables.pow10_128_dw0(34), tables.pow10_128_dw1(34));
        qExp -= 1;
    }
    coeff = arith.sub_128_128x128(coeff.dw0(), coeff.dw1(), 1, 0);
    if (arith.isZero_bool_128(coeff.dw0(), coeff.dw1())) {
        return d.d128_zero(signX, qExp);
    }
    return d.decimalFNZ_128(signX, qExp, coeff);
}
// MARK: - Tests

// nextUp / nextDown one-ulp stepping, the round-trip, the +0 → smallest
// subnormal boundary, and the infinity boundaries are reconciled by the shared
// Rosetta corpus (dectest dqNextPlus / dqNextMinus). No standalone tuples here.
