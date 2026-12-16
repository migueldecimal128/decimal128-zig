//! Natural log and base-10 log. A finite x above zero is computed in fixed point first
//! (fixed_point_elementary.zig, decimal128-c-libbid's method), which decides nearly every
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

pub fn d128_ln_tte(x: D128) D128 {
    return d128_ln_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_ln_rnd(x: D128, rnd: Round) D128 {
    return d128_ln_rnd_ctxnull(x, rnd, null);
}
pub fn d128_ln_ctx(x: D128, ctx: *Context) D128 {
    return d128_ln_rnd_ctxnull(x, ctx.round, ctx);
}

/// IEEE 754-2019 Section 9.2 log(x), the natural logarithm: correctly rounded in every
/// rounding direction.
pub fn d128_ln_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_ln_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    return logDispatch(x, false, rounding, ctxnull);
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
    return logDispatch(x, true, rounding, ctxnull);
}

/// The IEEE 754-2019 Section 9.2 special cases of log and log10 (zero,
/// negative, NaN, infinity, and log10 of an exact power of ten); any other
/// finite x goes to logImplFNZ.
fn logDispatch(x: D128, isLog10: bool, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, true); // log(±0) = −inf
        }
        if (d.d128_signFlag(x)) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .LOG_OF_NEG_NUMBER, d.D128_QNAN0);
        }
        if (isLog10 and isExactPowerOf10(x)) {
            return d.d128_fromInt64(d.d128_sciExp(x)); // log10(10^n) = n exactly
        }
        return logImplFNZ(x, isLog10, rounding, ctxnull);
    }
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .LOG_OF_NEG_NUMBER, d.D128_QNAN0);
    }
    return d.D128_POS_INFINITY; // log(+inf) = +inf
}

/// ln(x) or log10(x) for a finite x above zero, rounded once into D128. ln(1) = 0 is the
/// one exact natural log; log10's exact results take the fast path above.
fn logImplFNZ(x: D128, isLog10: bool, rounding: Round, ctxnull: ?*Context) D128 {
    if (fpe.fixedPointLog(x, if (isLog10) fpe.FIXED_POINT_BASE_10 else fpe.FIXED_POINT_BASE_E, rounding, ctxnull)) |r| return r;
    return mpe.roundUnroundedResult_ctxnull(mpe.multiPrecisionLog128(mpe.unpackedFromD128(x), isLog10), rounding, ctxnull);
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
