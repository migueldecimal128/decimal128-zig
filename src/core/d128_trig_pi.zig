// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 9.2 sinPi, cosPi and tanPi: sin, cos and tan of pi x, x in
//! half-revolutions, correctly rounded in every rounding direction. The exact results are the
//! zeros and poles of 9.2.1 and the values 1 and -1, with the preferred exponent 0 (9.2.2).
//! Every other result is inexact: for a rational x, sin pi x is rational only at 0, +-1/2 and
//! +-1 (Niven), and +-1/2 needs an x of the form n + 1/6, which is not a decimal; tan pi x
//! likewise only at 0 and +-1.
//!
//! x = c 10^-k is reduced exactly, in integers: its fraction of a revolution (2
//! half-revolutions; 1 for tanPi) is N / 10^k, which the symmetries fold to g in (0, 1/4], and
//! the result is sin, cos, tan or cot of pi g. An integer x (k at most 0) and the folds that
//! land on 0, 1/4 or 1/2 are the exact results; the rest go to the fixed-point kernels
//! (fixed_point_trig.zig) or, when their error bound does not decide the rounding, to the
//! base-2 float kernel (base2_float_kernel.zig).
//!
//! Ported from decimal128-c (core/src/D128TrigPi.c and core/include/D128TrigPi.h).
//!
//! In Zig: C's entry-point macro is written out, four entry points for each function.

const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const ft = @import("finalize_tte.zig"); // digitLen_u128
const fx = @import("fixed_point_exp_log.zig"); // lo64, hi64
const mpe = @import("multi_precision_elementary.zig"); // powerOfTen128
const fpe = @import("fixed_point_elementary.zig"); // fixedNudge
const fpt = @import("fixed_point_trig.zig"); // fixedPointTrigPi, fixedFractionOfTen
const base2_float_kernel = @import("base2_float_kernel.zig"); // TrigPiFunction, base2FloatTrigPi
const logb = @import("d128_logb_scaleb.zig"); // d128_fromInt64QExp_ctxnull
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

const TrigPiFunction = base2_float_kernel.TrigPiFunction;

fn kernel(fun: TrigPiFunction, neg: bool, n: u128, k: i64, a: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if ((fun == .TRIG_PI_FUNCTION_COS) and (ft.digitLen_u128(fx.lo64(n), fx.hi64(n)) - k <= -18)) {
        // cos pi g = 1 - (pi g)^2/2 + ..., g below 10^-18: less than a tenth of a unit below 1
        return fpe.fixedNudge(neg, 1, 0, false, rounding, ctxnull);
    }
    if (fpt.fixedPointTrigPi(fun, neg, n, k, a, rounding, ctxnull)) |r| return r;
    return base2_float_kernel.base2FloatTrigPi(fun, neg, n, k, a, rounding, ctxnull);
}

fn one(neg: bool, ctxnull: ?*Context) D128 {
    return logb.d128_fromInt64QExp_ctxnull(if (neg) -1 else 1, 0, ctxnull);
}

fn trigPiImpl(fun: TrigPiFunction, x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = trigPiImpl(fun, x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isNaN(x)) return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    if (d.d128_isInfinite(x)) return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .OUTSIDE_DOMAIN, d.D128_QNAN0);
    const xneg = d.d128_signFlag(x);
    const c: u128 = d.d128_u128(x).v;
    const k = -d.d128_qExp(x);
    if ((c == 0) or (k <= 0)) { // an integer: its multiples of 10 are even
        const odd = (k == 0) and ((fx.lo64(c) & 1) != 0);
        if (fun == .TRIG_PI_FUNCTION_COS) return one(odd, ctxnull);
        return d.d128_zero(if (fun == .TRIG_PI_FUNCTION_TAN) (xneg != odd) else xneg, 0); // 9.2.1
    }
    if (k > 34) { // |x| below 1/10
        return kernel(fun, if (fun == .TRIG_PI_FUNCTION_COS) false else xneg, c, k, 0, rounding, ctxnull);
    }
    // |x| = m + lo / 10^k, m odd or even
    var odd: bool = undefined;
    const dd = mpe.powerOfTen128(k);
    var lo = fpt.fixedFractionOfTen(&odd, c, k);
    if (lo == 0) {
        if (fun == .TRIG_PI_FUNCTION_COS) return one(odd, ctxnull);
        return d.d128_zero(if (fun == .TRIG_PI_FUNCTION_TAN) (xneg != odd) else xneg, 0);
    }
    var lo2 = lo +% lo;
    if (fun == .TRIG_PI_FUNCTION_TAN) {
        if (lo2 == dd) return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, xneg != odd); // 9.2.1
        var neg = xneg;
        if (dd < lo2) { // tan pi (1 - f) = -tan pi f
            lo = dd -% lo;
            lo2 = lo +% lo;
            neg = !neg;
        }
        const lo4 = lo2 +% lo2;
        if (lo4 == dd) return one(neg, ctxnull);
        if (lo4 < dd) return kernel(.TRIG_PI_FUNCTION_TAN, neg, lo, k, 0, rounding, ctxnull);
        return kernel(.TRIG_PI_FUNCTION_COT, neg, dd -% lo2, k, 1, rounding, ctxnull); // tan pi f = cot pi (1/2 - f)
    }
    // sin pi (m + f) = (-1)^m sin pi f, cos pi (m + f) = (-1)^m cos pi f
    var neg = if (fun == .TRIG_PI_FUNCTION_SIN) (xneg != odd) else odd;
    if (dd < lo2) { // sin pi (1 - f) = sin pi f, cos pi (1 - f) = -cos pi f
        lo = dd -% lo;
        lo2 = lo +% lo;
        if (fun == .TRIG_PI_FUNCTION_COS) neg = !neg;
    }
    if (!(lo2 < dd)) return if (fun == .TRIG_PI_FUNCTION_SIN) one(neg, ctxnull) else d.d128_zero(false, 0); // f = 1/2
    const lo4 = lo2 +% lo2;
    const near = !(dd < lo4); // f at most 1/4: the kernel of the function itself
    const kn: TrigPiFunction = if ((fun == .TRIG_PI_FUNCTION_SIN) == near) .TRIG_PI_FUNCTION_SIN else .TRIG_PI_FUNCTION_COS;
    if (near) return kernel(kn, neg, lo, k, 0, rounding, ctxnull);
    return kernel(kn, neg, dd -% lo2, k, 1, rounding, ctxnull); // sin pi f = cos pi (1/2 - f)
}

pub fn d128_sinPi_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return trigPiImpl(.TRIG_PI_FUNCTION_SIN, x, rounding, ctxnull);
}
pub fn d128_sinPi_tte(x: D128) D128 {
    return trigPiImpl(.TRIG_PI_FUNCTION_SIN, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_sinPi_rnd(x: D128, rnd: Round) D128 {
    return trigPiImpl(.TRIG_PI_FUNCTION_SIN, x, rnd, null);
}
pub fn d128_sinPi_ctx(x: D128, ctx: *Context) D128 {
    return trigPiImpl(.TRIG_PI_FUNCTION_SIN, x, ctx.round, ctx);
}

pub fn d128_cosPi_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return trigPiImpl(.TRIG_PI_FUNCTION_COS, x, rounding, ctxnull);
}
pub fn d128_cosPi_tte(x: D128) D128 {
    return trigPiImpl(.TRIG_PI_FUNCTION_COS, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_cosPi_rnd(x: D128, rnd: Round) D128 {
    return trigPiImpl(.TRIG_PI_FUNCTION_COS, x, rnd, null);
}
pub fn d128_cosPi_ctx(x: D128, ctx: *Context) D128 {
    return trigPiImpl(.TRIG_PI_FUNCTION_COS, x, ctx.round, ctx);
}

pub fn d128_tanPi_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return trigPiImpl(.TRIG_PI_FUNCTION_TAN, x, rounding, ctxnull);
}
pub fn d128_tanPi_tte(x: D128) D128 {
    return trigPiImpl(.TRIG_PI_FUNCTION_TAN, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_tanPi_rnd(x: D128, rnd: Round) D128 {
    return trigPiImpl(.TRIG_PI_FUNCTION_TAN, x, rnd, null);
}
pub fn d128_tanPi_ctx(x: D128, ctx: *Context) D128 {
    return trigPiImpl(.TRIG_PI_FUNCTION_TAN, x, ctx.round, ctx);
}
