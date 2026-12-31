// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 9.2 sinh, cosh, tanh, asinh, acosh and atanh, correctly rounded in
//! every rounding direction. Each result is inexact except at the 9.2.1 values (0, 1,
//! infinities); an exact zero takes the preferred exponent 0 (9.2.2).
//!
//! Ported from decimal128-c (core/src/D128Hyperbolic.c and core/include/D128Hyperbolic.h),
//! which ported it from decimal128-c-libbid 648b420 (src/bid128_trig.c, hyper): the special
//! values of IEEE 754-2019 9.2.1; for |x| below 10^-20, x (or 1 for cosh) nudged by the next
//! term of the series; tanh of |x| from 100 up, 1 nudged down; sinh and cosh of |x| from 10^5
//! up, overflow; the rest in fixed point (fixed_point_hyperbolic.zig) or, when its error bound
//! does not decide the rounding, in the base-2 float kernel (base2_float_kernel.zig):
//! correctly rounded. None of these values is exact: a function of a nonzero algebraic number
//! with a transcendental value (Lindemann-Weierstrass).
//!
//! In Zig: C's entry-point macro is written out, four entry points for each function.

const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const finalize = @import("finalize.zig"); // finalizeOverflow_ctxnull
const ft = @import("finalize_tte.zig"); // digitLen_u128
const fx = @import("fixed_point_exp_log.zig"); // lo64, hi64
const mpe = @import("multi_precision_elementary.zig"); // powerOfTen128
const fpe = @import("fixed_point_elementary.zig"); // fixedNudge
const fph = @import("fixed_point_hyperbolic.zig"); // fixedPointHyperbolic
const base2_float_kernel = @import("base2_float_kernel.zig"); // HyperbolicFunction, base2FloatHyperbolic
const logb = @import("d128_logb_scaleb.zig"); // d128_fromInt64QExp_ctxnull
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

const HyperbolicFunction = base2_float_kernel.HyperbolicFunction;

fn hyperbolicImpl(fun: HyperbolicFunction, x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = hyperbolicImpl(fun, x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isNaN(x)) return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    var neg = d.d128_signFlag(x);
    if (d.d128_isInfinite(x)) {
        if ((fun == .HYPERBOLIC_FUNCTION_ATANH) or ((fun == .HYPERBOLIC_FUNCTION_ACOSH) and neg)) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .OUTSIDE_DOMAIN, d.D128_QNAN0);
        }
        if (fun == .HYPERBOLIC_FUNCTION_TANH) return logb.d128_fromInt64QExp_ctxnull(if (neg) -1 else 1, 0, ctxnull);
        return if ((fun == .HYPERBOLIC_FUNCTION_COSH) or !neg) d.D128_POS_INFINITY else d.D128_NEG_INFINITY;
    }
    if (d.d128_isZero(x)) {
        if (fun == .HYPERBOLIC_FUNCTION_COSH) return logb.d128_fromInt64QExp_ctxnull(1, 0, ctxnull);
        if (fun == .HYPERBOLIC_FUNCTION_ACOSH) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .OUTSIDE_DOMAIN, d.D128_QNAN0);
        }
        return d.d128_zero(neg, 0);
    }
    const c: u128 = d.d128_u128(x).v;
    const q = d.d128_qExp(x);
    const n = ft.digitLen_u128(fx.lo64(c), fx.hi64(c));
    if ((fun == .HYPERBOLIC_FUNCTION_ACOSH) or (fun == .HYPERBOLIC_FUNCTION_ATANH)) {
        const one = (q + n == 1) and (c == mpe.powerOfTen128(n - 1));
        const below = q + n < 1;
        if (one and (fun == .HYPERBOLIC_FUNCTION_ATANH)) return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, neg);
        if (one and !neg) return d.d128_zero(false, 0); // acosh(1)
        if (if (fun == .HYPERBOLIC_FUNCTION_ATANH) !below else (below or neg)) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .OUTSIDE_DOMAIN, d.D128_QNAN0);
        }
    }
    if (q + n <= -20) { // 1 + x^2/2, or x and a term in x^3
        if (fun == .HYPERBOLIC_FUNCTION_COSH) return fpe.fixedNudge(false, 1, 0, true, rounding, ctxnull);
        return fpe.fixedNudge(neg, c, q, (fun == .HYPERBOLIC_FUNCTION_SINH) or (fun == .HYPERBOLIC_FUNCTION_ATANH), rounding, ctxnull);
    }
    if ((fun == .HYPERBOLIC_FUNCTION_TANH) and (q + n > 2)) return fpe.fixedNudge(neg, 1, 0, false, rounding, ctxnull); // 1 - 2e^-2|x|
    if (fun == .HYPERBOLIC_FUNCTION_COSH) neg = false;
    if (((fun == .HYPERBOLIC_FUNCTION_SINH) or (fun == .HYPERBOLIC_FUNCTION_COSH)) and (q + n > 5)) return finalize.finalizeOverflow_ctxnull(neg, rounding, ctxnull);
    if (fph.fixedPointHyperbolic(fun, neg, c, q, rounding, ctxnull)) |r| return r;
    return base2_float_kernel.base2FloatHyperbolic(fun, neg, c, q, rounding, ctxnull);
}

pub fn d128_sinh_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_SINH, x, rounding, ctxnull);
}
pub fn d128_sinh_tte(x: D128) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_SINH, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_sinh_rnd(x: D128, rnd: Round) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_SINH, x, rnd, null);
}
pub fn d128_sinh_ctx(x: D128, ctx: *Context) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_SINH, x, ctx.round, ctx);
}

pub fn d128_cosh_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_COSH, x, rounding, ctxnull);
}
pub fn d128_cosh_tte(x: D128) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_COSH, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_cosh_rnd(x: D128, rnd: Round) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_COSH, x, rnd, null);
}
pub fn d128_cosh_ctx(x: D128, ctx: *Context) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_COSH, x, ctx.round, ctx);
}

pub fn d128_tanh_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_TANH, x, rounding, ctxnull);
}
pub fn d128_tanh_tte(x: D128) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_TANH, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_tanh_rnd(x: D128, rnd: Round) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_TANH, x, rnd, null);
}
pub fn d128_tanh_ctx(x: D128, ctx: *Context) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_TANH, x, ctx.round, ctx);
}

pub fn d128_asinh_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_ASINH, x, rounding, ctxnull);
}
pub fn d128_asinh_tte(x: D128) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_ASINH, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_asinh_rnd(x: D128, rnd: Round) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_ASINH, x, rnd, null);
}
pub fn d128_asinh_ctx(x: D128, ctx: *Context) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_ASINH, x, ctx.round, ctx);
}

pub fn d128_acosh_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_ACOSH, x, rounding, ctxnull);
}
pub fn d128_acosh_tte(x: D128) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_ACOSH, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_acosh_rnd(x: D128, rnd: Round) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_ACOSH, x, rnd, null);
}
pub fn d128_acosh_ctx(x: D128, ctx: *Context) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_ACOSH, x, ctx.round, ctx);
}

pub fn d128_atanh_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_ATANH, x, rounding, ctxnull);
}
pub fn d128_atanh_tte(x: D128) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_ATANH, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_atanh_rnd(x: D128, rnd: Round) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_ATANH, x, rnd, null);
}
pub fn d128_atanh_ctx(x: D128, ctx: *Context) D128 {
    return hyperbolicImpl(.HYPERBOLIC_FUNCTION_ATANH, x, ctx.round, ctx);
}
