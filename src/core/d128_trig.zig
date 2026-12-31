// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 9.2 sin, cos and tan of x in radians, correctly rounded in every
//! rounding direction. Only sin(+-0), tan(+-0) (+-0) and cos(+-0) (+1) are exact, with the
//! preferred exponent 0 (9.2.1, 9.2.2): the sine, cosine and tangent of a nonzero algebraic
//! number are transcendental (Lindemann-Weierstrass). sin, cos and tan of an infinity are
//! invalid.
//!
//! After decimal128-c-libbid 648b420 (src/bid128_trig.c, trig) for the special values and the
//! tiny arguments: for |x| below 10^-20, x nudged toward zero (sin, x - x^3/6) or away from it
//! (tan, x + x^3/3), and 1 nudged down (cos, 1 - x^2/2). The rest in fixed point
//! (fixed_point_trig.zig) for |x| below 10^38, with a 4-word series behind it for |x| below
//! 10^-3, and otherwise, or when its error bound does not decide the rounding, in the
//! base-2 float kernel (base2_float_kernel.zig), whose reduction takes any exponent:
//! correctly rounded.
//!
//! Ported from decimal128-c (core/src/D128Trig.c and core/include/D128Trig.h).
//!
//! In Zig: C's entry-point macro is written out, four entry points for each function.

const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const ft = @import("finalize_tte.zig"); // digitLen_u128
const fx = @import("fixed_point_exp_log.zig"); // lo64, hi64
const fpe = @import("fixed_point_elementary.zig"); // fixedNudge
const fpt = @import("fixed_point_trig.zig"); // fixedPointTrig, fixedPointTrigNearZero
const base2_float_kernel = @import("base2_float_kernel.zig"); // TrigFunction, base2FloatTrig
const logb = @import("d128_logb_scaleb.zig"); // d128_fromInt64QExp_ctxnull
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

const TrigFunction = base2_float_kernel.TrigFunction;

fn trigImpl(fun: TrigFunction, x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = trigImpl(fun, x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isNaN(x)) return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    if (d.d128_isInfinite(x)) return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .OUTSIDE_DOMAIN, d.D128_QNAN0);
    const neg = d.d128_signFlag(x);
    if (d.d128_isZero(x)) {
        if (fun == .TRIG_FUNCTION_COS) return logb.d128_fromInt64QExp_ctxnull(1, 0, ctxnull);
        return d.d128_zero(neg, 0);
    }
    const c: u128 = d.d128_u128(x).v;
    const q = d.d128_qExp(x);
    const n = ft.digitLen_u128(fx.lo64(c), fx.hi64(c));
    if (q + n <= -20) { // 1 - x^2/2, or x and a term in x^3
        if (fun == .TRIG_FUNCTION_COS) return fpe.fixedNudge(false, 1, 0, false, rounding, ctxnull);
        return fpe.fixedNudge(neg, c, q, fun == .TRIG_FUNCTION_TAN, rounding, ctxnull);
    }
    if (q + n <= 38) {
        if (fpt.fixedPointTrig(fun, neg, c, q, rounding, ctxnull)) |r| return r;
    }
    if (q + n <= -3) {
        if (fpt.fixedPointTrigNearZero(fun, neg, c, q, rounding, ctxnull)) |r| return r;
    }
    return base2_float_kernel.base2FloatTrig(fun, neg, c, q, rounding, ctxnull);
}

pub fn d128_sin_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return trigImpl(.TRIG_FUNCTION_SIN, x, rounding, ctxnull);
}
pub fn d128_sin_tte(x: D128) D128 {
    return trigImpl(.TRIG_FUNCTION_SIN, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_sin_rnd(x: D128, rnd: Round) D128 {
    return trigImpl(.TRIG_FUNCTION_SIN, x, rnd, null);
}
pub fn d128_sin_ctx(x: D128, ctx: *Context) D128 {
    return trigImpl(.TRIG_FUNCTION_SIN, x, ctx.round, ctx);
}

pub fn d128_cos_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return trigImpl(.TRIG_FUNCTION_COS, x, rounding, ctxnull);
}
pub fn d128_cos_tte(x: D128) D128 {
    return trigImpl(.TRIG_FUNCTION_COS, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_cos_rnd(x: D128, rnd: Round) D128 {
    return trigImpl(.TRIG_FUNCTION_COS, x, rnd, null);
}
pub fn d128_cos_ctx(x: D128, ctx: *Context) D128 {
    return trigImpl(.TRIG_FUNCTION_COS, x, ctx.round, ctx);
}

pub fn d128_tan_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return trigImpl(.TRIG_FUNCTION_TAN, x, rounding, ctxnull);
}
pub fn d128_tan_tte(x: D128) D128 {
    return trigImpl(.TRIG_FUNCTION_TAN, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_tan_rnd(x: D128, rnd: Round) D128 {
    return trigImpl(.TRIG_FUNCTION_TAN, x, rnd, null);
}
pub fn d128_tan_ctx(x: D128, ctx: *Context) D128 {
    return trigImpl(.TRIG_FUNCTION_TAN, x, ctx.round, ctx);
}
