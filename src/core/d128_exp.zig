//! exp(x) = e^x and exp10(x) = 10^x. The finite non-zero magnitude is computed in the
//! 48-digit D48 domain (D128ExpD48: range reduction, a [12/12] Pade approximation,
//! three squarings), then rounded once into D128 with the caller's rounding. A
//! non-special exp/exp10 result is irrational, hence always INEXACT. Correctly rounded
//! except in the documented 1-ulp gap for arguments very close to 0 in directed modes
//! (CrossPlatformArchitecture.md Section 12, "Transcendental Accuracy").

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const verify = @import("../verify.zig").verify;
const expd48 = @import("d128_exp_d48.zig");
pub fn d128_exp_tte(x: D128) D128 {
    return d128_exp_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_exp_rnd(x: D128, rnd: Round) D128 {
    return d128_exp_rnd_ctxnull(x, rnd, null);
}
pub fn d128_exp_ctx(x: D128, ctx: *Context) D128 {
    return d128_exp_rnd_ctxnull(x, ctx.round, ctx);
}

/// IEEE 754-2019 Section 9.2 exp(x) = e^x. The finite nonzero magnitude is
/// computed in the 48-digit D48 domain (range reduction, a [12/12] Pade
/// approximant, three squarings), then rounded once with the caller's rounding.
/// A non-special result is irrational, hence always inexact. Correctly rounded,
/// except within the documented 1-ulp gap (CrossPlatformArchitecture.md,
/// "Transcendental accuracy").
pub fn d128_exp_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_exp_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    return expDispatch(x, false, rounding, ctxnull);
}
pub fn d128_exp10_tte(x: D128) D128 {
    return d128_exp10_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_exp10_rnd(x: D128, rnd: Round) D128 {
    return d128_exp10_rnd_ctxnull(x, rnd, null);
}
pub fn d128_exp10_ctx(x: D128, ctx: *Context) D128 {
    return d128_exp10_rnd_ctxnull(x, ctx.round, ctx);
}

pub fn d128_exp10_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_exp10_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    return expDispatch(x, true, rounding, ctxnull);
}

fn expDispatch(x: D128, isExp10: bool, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            return d.d128_fromInt64(1); // exp(±0) = 1 exactly
        }
        return if (isExp10) expd48.exp10ImplFNZ_d48(x, rounding, ctxnull) else expd48.expImplFNZ_d48(x, rounding, ctxnull);
    }
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    if (d.d128_signFlag(x)) {
        return d.d128_zero(false, 0); // exp(−inf) = +0
    }
    return d.D128_POS_INFINITY; // exp(+inf) = +inf
}

// MARK: - Tests

const parse = @import("d128_parse.zig");
const print = @import("d128_print.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");
