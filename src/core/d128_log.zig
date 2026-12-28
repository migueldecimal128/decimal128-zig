// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Natural log, base-2 log and base-10 log. A finite x above zero is computed in fixed point
//! first (fixed_point_elementary.zig, decimal128-c-libbid's method), which decides nearly every
//! result; the rest are computed in multiple precision to as many digits as the rounding
//! needs (multi_precision_elementary.zig, Go's math/decimal method). Either way the result
//! is rounded once: correctly rounded in every rounding direction. Ported from decimal128-c
//! (core/src/D128Log.c).

const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const tables = @import("../primitive/primitive_tables.zig");
const verify = @import("../verify.zig").verify;
const fpe = @import("fixed_point_elementary.zig");
const mpe = @import("multi_precision_elementary.zig");

pub fn d128_log_tte(x: D128) D128 {
    return d128_log_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_log_rnd(x: D128, rnd: Round) D128 {
    return d128_log_rnd_ctxnull(x, rnd, null);
}
pub fn d128_log_ctx(x: D128, ctx: *Context) D128 {
    return d128_log_rnd_ctxnull(x, ctx.round, ctx);
}

/// IEEE 754-2019 Section 9.2 log(x), the natural logarithm: correctly rounded in every
/// rounding direction.
pub fn d128_log_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_log_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    return logDispatch(x, fpe.FIXED_POINT_BASE_E, rounding, ctxnull);
}
pub fn d128_log2_tte(x: D128) D128 {
    return d128_log2_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_log2_rnd(x: D128, rnd: Round) D128 {
    return d128_log2_rnd_ctxnull(x, rnd, null);
}
pub fn d128_log2_ctx(x: D128, ctx: *Context) D128 {
    return d128_log2_rnd_ctxnull(x, ctx.round, ctx);
}

/// IEEE 754-2019 Section 9.2 log2(x), correctly rounded: exact (k) for x = 2^k.
pub fn d128_log2_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_log2_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    return logDispatch(x, fpe.FIXED_POINT_BASE_2, rounding, ctxnull);
}
pub fn d128_log10_tte(x: D128) D128 {
    return d128_log10_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_log10_rnd(x: D128, rnd: Round) D128 {
    return d128_log10_rnd_ctxnull(x, rnd, null);
}
pub fn d128_log10_ctx(x: D128, ctx: *Context) D128 {
    return d128_log10_rnd_ctxnull(x, ctx.round, ctx);
}

pub fn d128_log10_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_log10_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    return logDispatch(x, fpe.FIXED_POINT_BASE_10, rounding, ctxnull);
}

/// The IEEE 754-2019 Section 9.2 special cases of log, log2 and log10 (zero,
/// negative, NaN, infinity, and log10 of an exact power of ten); any other
/// finite x goes to logImplFNZ.
fn logDispatch(x: D128, base: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFinite(x)) {
        if (d.d128_isZero(x)) {
            return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, true); // log(±0) = −inf
        }
        if (d.d128_signFlag(x)) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .LOG_OF_NEG_NUMBER, d.D128_QNAN0);
        }
        if (base == fpe.FIXED_POINT_BASE_10 and isExactPowerOf10(x)) {
            return d.d128_fromInt64(d.d128_sciExp(x)); // log10(10^n) = n exactly
        }
        return logImplFNZ(x, base, rounding, ctxnull);
    }
    if (d.d128_isNaN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isInfinite(x), "");
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .LOG_OF_NEG_NUMBER, d.D128_QNAN0);
    }
    return d.D128_POS_INFINITY; // log(+inf) = +inf
}

/// ln(x), log2(x) or log10(x) for a finite x above zero, rounded once into D128. ln(1) = 0
/// is the one exact natural log; log10's exact results take the fast path above; log2 of a
/// power of two, 2^k, is k, which the fixed point leaves undecided and the multiple-precision
/// path finds.
fn logImplFNZ(x: D128, base: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (fpe.fixedPointLog(x, base, rounding, ctxnull)) |r| return r;
    const u = mpe.unpackedFromD128(x);
    const r = if (base == fpe.FIXED_POINT_BASE_2) mpe.multiPrecisionLog2_128(u) else mpe.multiPrecisionLog128(u, base == fpe.FIXED_POINT_BASE_10);
    return mpe.roundUnroundedResult_ctxnull(r, rounding, ctxnull);
}

// True iff x is exactly an integer power of ten (1*10^n) -- the log10 fast path.
pub fn isExactPowerOf10(x: D128) bool {
    const digitLen = d.d128_digitLen(x);
    const c = d.d128_u128(x);
    return tables.cmp_int_128x128_pow10(c.dw0(), c.dw1(), digitLen - 1) == 0;
}

// MARK: - Tests

const parse = @import("d128_parse.zig");
const print = @import("d128_print.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");
