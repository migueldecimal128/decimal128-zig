//! Natural log and base-10 log. The finite non-zero magnitude is computed in the
//! 48-digit D48 domain (D128LogD48: argument reduction, square-root reduction, an
//! [11/12] Pade approximation), then rounded once into D128 with the caller's rounding.
//! Correctly rounded except in the documented 1-ulp gap for arguments very close to 1
//! in directed modes (CrossPlatformArchitecture.md Section 12, "Transcendental
//! Accuracy").

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const tables = @import("../primitive/primitive_tables.zig");
const verify = @import("../verify.zig").verify;
const d48mod = @import("d48.zig");
const logd48 = @import("d128_log_d48.zig");
const decide = @import("d48_decide.zig");
pub fn d128_ln_tte(x: D128) D128 {
    return d128_ln_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_ln_rnd(x: D128, rnd: Round) D128 {
    return d128_ln_rnd_ctxnull(x, rnd, null);
}
pub fn d128_ln_ctx(x: D128, ctx: *Context) D128 {
    return d128_ln_rnd_ctxnull(x, ctx.round, ctx);
}

/// IEEE 754-2019 Section 9.2 log(x), the natural logarithm. The finite nonzero
/// magnitude is computed in the 48-digit D48 domain (argument reduction,
/// square-root reduction, an [11/12] Pade approximant), then rounded once with
/// the caller's rounding. Correctly rounded, except within the documented 1-ulp
/// gap (CrossPlatformArchitecture.md, "Transcendental accuracy").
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

/// The D48 magnitude (D128LogD48), rounded once into D128.
fn logImplFNZ(x: D128, isLog10: bool, rounding: Round, ctxnull: ?*Context) D128 {
    const r = logd48.d48_logMagnitude(logd48.d48_fromD128(x, false), isLog10);
    const result = decide.finalizeD48_ctxnull(r, rounding, ctxnull);

    // A non-zero ln/log10 of a finite value is irrational -- always INEXACT. The
    // final round usually sets it, but when the 48-digit value lands on an
    // exact-looking value the round sees no residue, so force the flag. (r == 0
    // is the lone exact case, ln(1) = 0; log10 exacts are power-of-10
    // fast-pathed in logDispatch.) ln / log10 have no exact rule beyond those,
    // so they don't run the boundary test: a result near a rounding boundary is
    // rounded as is (the documented 1-ulp gap near 1, CrossPlatformArchitecture.md §12).
    if (d48mod.d48_isZero(r)) {
        return result;
    }
    return decide.d48_forceInexact(result, ctxnull);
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
