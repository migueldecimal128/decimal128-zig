// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 9.2 logp1 = ln(1 + x), log2p1 = log2(1 + x), log10p1 = log10(1 + x),
//! expm1 = e^x - 1, exp2m1 = 2^x - 1 and exp10m1 = 10^x - 1. A finite non-zero x is computed in fixed point
//! first (fixed_point_elementary.zig, decimal128-c-libbid's method), which decides nearly
//! every result; the rest are computed in multiple precision to as many digits as the
//! rounding needs (multi_precision_elementary.zig, Go's math/decimal method). Either way
//! the result is rounded once: correctly rounded in every rounding direction. The exact
//! results are log2(1 + x) = k for 1 + x = 2^k, log10(1 + x) = k for 1 + x = 10^k, and
//! 2^k - 1 and 10^k - 1 for an integer k when 34 digits hold them. Ported from decimal128-c (core/src/D128LogP1ExpM1.c).

const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const finalize = @import("finalize.zig");
const cmpm = @import("d128_arith_compare.zig");
const fpe = @import("fixed_point_elementary.zig");
const mpe = @import("multi_precision_elementary.zig");
const verify = @import("../verify.zig").verify;
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

const D128_LOGP1_ONE = d.d128_fromInt64(1);
const D128_EXP10M1_OVERFLOW = d.d128_fromInt64(6200);
const D128_EXP2M1_OVERFLOW = d.d128_fromInt64(21000);

const LOGP1_BASE_E: i64 = 0;
const LOGP1_BASE_2: i64 = 2;
const LOGP1_BASE_10: i64 = 10;

// MARK: - logp1 / log2p1 / log10p1 ladders

pub fn d128_logp1_tte(x: D128) D128 {
    return d128_logp1_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_logp1_rnd(x: D128, rnd: Round) D128 {
    return d128_logp1_rnd_ctxnull(x, rnd, null);
}
pub fn d128_logp1_ctx(x: D128, ctx: *Context) D128 {
    return d128_logp1_rnd_ctxnull(x, ctx.round, ctx);
}
/// IEEE 754-2019 Section 9.2 logp1(x) = ln(1 + x): accurate for x near 0, where ln(1 + x)
/// composed in decimal128 loses digits; correctly rounded in every rounding direction.
pub fn d128_logp1_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_logp1_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    return logP1Dispatch(x, LOGP1_BASE_E, rounding, ctxnull);
}

pub fn d128_log2p1_tte(x: D128) D128 {
    return d128_log2p1_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_log2p1_rnd(x: D128, rnd: Round) D128 {
    return d128_log2p1_rnd_ctxnull(x, rnd, null);
}
pub fn d128_log2p1_ctx(x: D128, ctx: *Context) D128 {
    return d128_log2p1_rnd_ctxnull(x, ctx.round, ctx);
}
pub fn d128_log2p1_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_log2p1_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    return logP1Dispatch(x, LOGP1_BASE_2, rounding, ctxnull);
}

pub fn d128_log10p1_tte(x: D128) D128 {
    return d128_log10p1_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_log10p1_rnd(x: D128, rnd: Round) D128 {
    return d128_log10p1_rnd_ctxnull(x, rnd, null);
}
pub fn d128_log10p1_ctx(x: D128, ctx: *Context) D128 {
    return d128_log10p1_rnd_ctxnull(x, ctx.round, ctx);
}
pub fn d128_log10p1_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_log10p1_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    return logP1Dispatch(x, LOGP1_BASE_10, rounding, ctxnull);
}

// MARK: - expm1 / exp10m1 ladders

pub fn d128_expm1_tte(x: D128) D128 {
    return d128_expm1_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_expm1_rnd(x: D128, rnd: Round) D128 {
    return d128_expm1_rnd_ctxnull(x, rnd, null);
}
pub fn d128_expm1_ctx(x: D128, ctx: *Context) D128 {
    return d128_expm1_rnd_ctxnull(x, ctx.round, ctx);
}
pub fn d128_expm1_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_expm1_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isFinite(x)) {
        if (d.d128_isZero(x)) {
            return x; // expm1(±0) = ±0
        }
        return expM1FNZ(x, rounding, ctxnull);
    }
    return expM1NonFinite(x, ctxnull);
}

pub fn d128_exp2m1_tte(x: D128) D128 {
    return d128_exp2m1_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_exp2m1_rnd(x: D128, rnd: Round) D128 {
    return d128_exp2m1_rnd_ctxnull(x, rnd, null);
}
pub fn d128_exp2m1_ctx(x: D128, ctx: *Context) D128 {
    return d128_exp2m1_rnd_ctxnull(x, ctx.round, ctx);
}
pub fn d128_exp2m1_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_exp2m1_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isFinite(x)) {
        if (d.d128_isZero(x)) {
            return x; // exp2m1(±0) = ±0
        }
        return exp2M1FNZ(x, rounding, ctxnull);
    }
    return expM1NonFinite(x, ctxnull);
}

pub fn d128_exp10m1_tte(x: D128) D128 {
    return d128_exp10m1_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_exp10m1_rnd(x: D128, rnd: Round) D128 {
    return d128_exp10m1_rnd_ctxnull(x, rnd, null);
}
pub fn d128_exp10m1_ctx(x: D128, ctx: *Context) D128 {
    return d128_exp10m1_rnd_ctxnull(x, ctx.round, ctx);
}
pub fn d128_exp10m1_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_exp10m1_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isFinite(x)) {
        if (d.d128_isZero(x)) {
            return x; // exp10m1(±0) = ±0
        }
        return exp10M1FNZ(x, rounding, ctxnull);
    }
    return expM1NonFinite(x, ctxnull);
}

// MARK: - Special values (IEEE 754-2019 §9.2)

/// Log family: -1 -> -inf with divideByZero; below -1 (and -inf) -> invalid; +inf -> +inf.
fn logP1Dispatch(x: D128, base: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFinite(x)) {
        if (d.d128_isZero(x)) {
            return x; // ±0, sign and exponent kept
        }
        if (d.d128_signFlag(x)) {
            const cmp = cmpm.cmpMagFnzFnz(x, D128_LOGP1_ONE);
            if (cmp == 0) {
                return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, true);
            }
            if (cmp > 0) {
                return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .LOG_OF_NEG_NUMBER, d.D128_QNAN0);
            }
        }
        return logP1FNZ(x, base, rounding, ctxnull);
    }
    if (d.d128_isNaN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isInfinite(x), "");
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .LOG_OF_NEG_NUMBER, d.D128_QNAN0);
    }
    return d.D128_POS_INFINITY;
}

/// Exp family: +inf -> +inf, -inf -> -1 exactly, NaN propagates.
fn expM1NonFinite(x: D128, ctxnull: ?*Context) D128 {
    if (d.d128_isNaN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isInfinite(x), "");
    return if (d.d128_signFlag(x)) d.d128_fromInt64(-1) else d.D128_POS_INFINITY;
}

// MARK: - Log family

/// ln(1 + x) / ln(base) for a finite non-zero x > -1.
fn logP1FNZ(x: D128, base: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (fpe.fixedPointLogOnePlus(x, base, rounding, ctxnull)) |r| return r;
    return mpe.roundUnroundedResult_ctxnull(mpe.multiPrecisionLogOnePlus128(mpe.unpackedFromD128(x), base), rounding, ctxnull);
}

// MARK: - Exp family

/// e^x - 1 for a finite non-zero x.
fn expM1FNZ(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (!d.d128_signFlag(x) and (d.d128_sciExp(x) >= 6)) {
        return finalize.finalizeOverflow_ctxnull(false, rounding, ctxnull);
    }
    if (fpe.fixedPointExpMinusOne(x, fpe.FIXED_POINT_BASE_E, rounding, ctxnull)) |r| return r;
    // x <= -10^6 is -1 and a little: the multiple-precision path says so without the
    // exponential.
    const t = if (d.d128_sciExp(x) >= 6) d.d128_fromInt64(-1000000) else x;
    return mpe.roundUnroundedResult_ctxnull(mpe.multiPrecisionExpMinusOne128(mpe.unpackedFromD128(t), LOGP1_BASE_E), rounding, ctxnull);
}

/// 10^x - 1 for a finite non-zero x.
fn exp10M1FNZ(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (!d.d128_signFlag(x) and (cmpm.cmpMagFnzFnz(x, D128_EXP10M1_OVERFLOW) > 0)) {
        return finalize.finalizeOverflow_ctxnull(false, rounding, ctxnull); // x > 6200
    }
    if (fpe.fixedPointExpMinusOne(x, fpe.FIXED_POINT_BASE_10, rounding, ctxnull)) |r| return r;
    // x <= -10^6 is -1 and a little, as for x = -10^6.
    const t = if (d.d128_sciExp(x) >= 6) d.d128_fromInt64(-1000000) else x;
    return mpe.roundUnroundedResult_ctxnull(mpe.multiPrecisionExpMinusOne128(mpe.unpackedFromD128(t), LOGP1_BASE_10), rounding, ctxnull);
}

/// 2^x - 1 for a finite non-zero x.
fn exp2M1FNZ(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (!d.d128_signFlag(x) and (cmpm.cmpMagFnzFnz(x, D128_EXP2M1_OVERFLOW) > 0)) {
        return finalize.finalizeOverflow_ctxnull(false, rounding, ctxnull); // x > 21000: 2^x > 10^6321
    }
    if (fpe.fixedPointExpMinusOne(x, fpe.FIXED_POINT_BASE_2, rounding, ctxnull)) |r| return r;
    // x <= -10^6 is -1 and a little, as for x = -10^6.
    const t = if (d.d128_sciExp(x) >= 6) d.d128_fromInt64(-1000000) else x;
    return mpe.roundUnroundedResult_ctxnull(mpe.multiPrecisionExpMinusOne128(mpe.unpackedFromD128(t), LOGP1_BASE_2), rounding, ctxnull);
}
