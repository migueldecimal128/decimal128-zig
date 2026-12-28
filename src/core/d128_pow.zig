// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 9.2 pow(x, y): x raised to a decimal power. Integer exponents in
//! i32 delegate to d128_pown; a larger integer y keeps x's sign iff y is odd
//! (powHugeIntegerY). A finite non-zero x^y takes the fixed-point path first
//! (d128_pow_fixed_point.zig), which decides nearly every inexact result; the rest, and the
//! exact results, are computed in multiple precision to as many digits as the rounding
//! needs (multi_precision_elementary.zig, Go's math/decimal method) and rounded once:
//! correctly rounded in every rounding direction. An exact result takes the GDAS preferred
//! exponent floor(y*Q(x)), an inexact one keeps all 34 digits (IEEE 754-2019 §5.2).
//! Ported from decimal128-c (core/src/D128Pow.c).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const compare = @import("d128_arith_compare.zig");
const pown = @import("d128_pown.zig");
const toint = @import("d128_to_integral.zig");
const div_pow10 = @import("div_pow10.zig");
const mpe = @import("multi_precision_elementary.zig");
const fixedpow = @import("d128_pow_fixed_point.zig");

const INT32_MIN: i64 = std.math.minInt(i32);
const INT32_MAX: i64 = std.math.maxInt(i32);

pub fn d128_pow_tte(x: D128, y: D128) D128 {
    return d128_pow_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}

pub fn d128_pow_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_pow_rnd_ctxnull(x, y, rnd, null);
}

pub fn d128_pow_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_pow_rnd_ctxnull(x, y, ctx.round, ctx);
}

/// IEEE 754-2019 Section 9.2 pow(x, y): x raised to a decimal power. An integer y
/// delegates to pown (or, beyond 32 bits, to powHugeIntegerY). Correctly rounded in every
/// rounding direction; an exact result takes the GDAS preferred exponent floor(y * Q(x)).
pub fn d128_pow_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_pow_rnd_ctxnull(x, y, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d128_isExactIntegral(y)) {
        const n = toint.d128_toInt64TowardZero_ctxnull(y, null);
        if ((n > INT32_MIN) and (n <= INT32_MAX)) {
            return pown.d128_pown_rnd_ctxnull(x, n, rounding, ctxnull);
        }
        return powHugeIntegerY(x, y, rounding, ctxnull);
    }

    if (d.d128_isNaN(x) or d.d128_isNaN(y)) {
        // pow(1, qNaN) = 1 with no exception (IEEE 754-2019 §9.2).
        if (d.d128_isFiniteNonzero(x) and !d.d128_signFlag(x) and d.d128_isQuietNaN(y) and (compare.cmpMagFnzFnz(x, D128_POW_ONE) == 0)) {
            return d.d128_fromInt64(1);
        }
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }

    if (d.d128_isZero(x)) {
        if (d.d128_isInfinite(y)) {
            return if (d.d128_signFlag(y)) d.D128_POS_INFINITY else d.d128_zero(false, 0);
        }
        return powZerFnz(y, ctxnull);
    }
    if (d.d128_isInfinite(x)) {
        if (d.d128_isInfinite(y)) {
            return powFnzInf(x, y);
        }
        return powInfFnz(y);
    }
    if (d.d128_isInfinite(y)) {
        return powFnzInf(x, y);
    }
    return powFnzFnz(x, y, rounding, ctxnull);
}

/// pow(x, y) for an integer y outside pown's i32 window (|y| >= 2^31): x's sign survives
/// iff y is odd (IEEE 754-2019 Section 9.2.1); +/-0 and +/-1 take pown's cohorts. A finite
/// non-zero |x| != 1 is computed in multiple precision, as Go's math/decimal does: by pown
/// for |y| < 2^62, else as e^(y ln |x|).
fn powHugeIntegerY(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isNaN(x)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    const neg = d.d128_signFlag(x) and d128_isOddIntegral(y);
    const yNeg = d.d128_signFlag(y);
    if (d.d128_isZero(x)) {
        if (yNeg) {
            return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, neg); // ±∞, divideByZero
        }
        return d.d128_zero(neg, d.d128_qExp(x) * 9999); // pownZER's cohort (clamped)
    }
    if (d.d128_isInfinite(x)) {
        return if (yNeg) d.d128_zero(neg, 0) else d.d128_infinity(neg);
    }
    // |x| == 1: pown's cohort, clamp(y·Q(x), −33, 0); |y| >= 2^31 and Q(x) <= 0.
    if (compare.cmpMagFnzFnz(x, D128_POW_ONE) == 0) {
        const q: i64 = if ((d.d128_qExp(x) < 0) and !yNeg) -33 else 0;
        return pown.d128_oneWithQExp(neg, q);
    }
    // multiPrecisionPow128 gives x's sign to an odd y, so neg is not needed here.
    return mpe.roundUnroundedResult_ctxnull(mpe.multiPrecisionPow128(mpe.unpackedFromD128(x), mpe.unpackedFromD128(y)), rounding, ctxnull);
}

/// pow(+/-0, y), y finite non-integer. Sign is always positive (y can't be odd).
fn powZerFnz(y: D128, ctxnull: ?*Context) D128 {
    if (d.d128_signFlag(y)) {
        return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, false); // y<0 → +inf
    }
    return d.d128_zero(false, 0); // y>0 → +0
}

/// pow(+/-inf, y), y finite non-integer.
fn powInfFnz(y: D128) D128 {
    if (d.d128_signFlag(y)) {
        return d.d128_zero(false, 0); // y<0 → +0
    }
    return d.D128_POS_INFINITY; // y>0 → +inf
}

/// pow(x, +/-inf), x finite non-zero or +/-inf.
fn powFnzInf(x: D128, y: D128) D128 {
    if (d.d128_isFiniteNonzero(x) and (compare.cmpMagFnzFnz(x, D128_POW_ONE) == 0)) {
        return d.d128_fromInt64(1);
    }
    const xLessThanOne = d.d128_isFiniteNonzero(x) and (d.d128_sciExp(x) < 0);
    const yNeg = d.d128_signFlag(y);
    return if (xLessThanOne != yNeg) d.d128_zero(false, 0) else d.D128_POS_INFINITY;
}

fn powFnzFnz(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    // Negative base with non-integer exponent -> invalid.
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .POWER_OF_NEG_BASE_NON_INTEGER_EXPONENT, d.D128_QNAN0);
    }
    // Fixed point first (decimal128-c-libbid's method): it decides nearly every result. What
    // it leaves (exact results, which take the preferred exponent; results within its error
    // of a rounding boundary; the ends of the range) takes the multiple-precision path.
    if (fixedpow.d128_powFixedPoint(x, y, rounding, ctxnull)) |r| {
        return r;
    }
    return mpe.roundUnroundedResult_ctxnull(mpe.multiPrecisionPow128(mpe.unpackedFromD128(x), mpe.unpackedFromD128(y)), rounding, ctxnull);
}

/// True iff x is an exact integer (a finite value with no fractional part).
pub fn d128_isExactIntegral(x: D128) bool {
    if (!d.d128_isFinite(x)) {
        return false;
    }
    if (d.d128_isZero(x)) {
        return true;
    }
    const q = d.d128_qExp(x);
    if (q >= 0) {
        return true;
    }
    const drop = -q;
    const digitLen = d.d128_digitLen(x);
    if (drop >= digitLen) {
        return false; // |x| < 1, nonzero
    }
    const qr = div_pow10.div_128_pow10_q128res(d.d128_u128(x), drop);
    return qr.residue == residue.RESIDUE_EXACT;
}

/// True iff x is an odd integer. The caller guarantees x is an exact integer.
fn d128_isOddIntegral(x: D128) bool {
    const q = d.d128_qExp(x);
    if (q > 0) {
        return false; // a multiple of 10
    }
    const c = d.d128_u128(x);
    if (q == 0) {
        return (c.dw0() & 1) != 0;
    }
    const qr = div_pow10.div_128_pow10_q128res(c, -q);
    return (qr.quotDw0 & 1) != 0;
}
// MARK: - Tests

const print = @import("d128_print.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");
const D128_POW_ONE = d.d128_fromInt64(1);
