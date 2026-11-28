//! IEEE 754-2019 Section 9.2 lnp1, log2p1, log10p1, expm1, exp10m1
//! (LogP1ExpM1WorkOrder.md), each in D48 with one final rounding. Correctly rounded
//! except in the documented 1-ulp gap (CrossPlatformArchitecture.md Section 12,
//! "Transcendental Accuracy").
//!
//! Log family, L = ln(1 + x): |x| < 10^-5 runs the log1p series on x (exact in D48,
//! accurate relative to x however small); otherwise t = 1 + x is formed in D48 -- exact
//! for 10^-5 <= |x| < 10^48 -- and d48_logMagnitude(t) sees t - 1 = x exactly. log10p1
//! / log2p1 divide L by ln 10 / ln 2.
//!
//! Exp family: |x| < 10^-5 runs the expm1 series (on x * ln10 for exp10m1); otherwise
//! the exp / exp10 kernel gives S = e^x / 10^x and r = S - 1 in D48, with the ambiguity
//! bound scaled by the digits the subtraction cancels.
//!
//! A result near a rounding boundary goes, in order, to the exact rules, the tiny
//! rules, then R2 / RN / RP (LogP1ExpM1WorkOrder.md Section 3); one none of them
//! decides is rounded as is.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const finalize = @import("finalize.zig");
const residue = @import("../primitive/residue.zig");
const U128 = @import("../primitive/u128.zig").U128;
const arith = @import("../primitive/u128_arith.zig");
const tables = @import("../primitive/primitive_tables.zig");
const u320m = @import("../primitive/u320.zig");
const U320 = u320m.U320;
const mulm = @import("../primitive/u320_mul.zig");
const recip = @import("../primitive/div_pow10_recipmul320.zig");
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const d48addsub = @import("d48_addsub.zig");
const d48cmp = @import("d48_compare.zig");
const d48div = @import("d48_div.zig");
const d48fma = @import("d48_fma.zig");
const d48round = @import("d48_round_to_integral.zig");
const logd48 = @import("d128_log_d48.zig");
const lc = @import("d48_log_constants.zig");
const ec = @import("d48_exp_constants.zig");
const expd48 = @import("d128_exp_d48.zig");
const decide = @import("d48_decide.zig");
const logm = @import("d128_log.zig");
const powm = @import("d128_pow.zig");
const pownm = @import("d128_pown.zig");
const cmpm = @import("d128_arith_compare.zig");
const verify = @import("../verify.zig").verify;
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");
const D48_EXP10M1_MINUS_ONE = d48mod.d48_fromInt32(50);
const D128_LOGP1_ONE = d.d128_fromInt64(1);
const D48_EXP10M1_OVERFLOW = d48mod.d48_fromInt32(6200);

// Ambiguity bounds, in units of the D48 result's 48th digit (§2; Phase 0 maxima:
// series 6, log kernel 570, exp kernel 45 units of S). The +1 is the divide by
// ln 10 / ln 2 (log family).
const E_SERIES_D48 = U320.fromDw0(100);
const E_LOG_D48 = U320.fromDw0(10_000);

/// The series / kernel switch: |x| < 10^-5, i.e. sciExp(x) < -5.
const SERIES_SCI_EXP: i64 = -5;

/// R2 holds for sciExp(x) < R2_SCI_EXP (Phase 0: valid through −18, fails at −17).
const R2_SCI_EXP: i64 = -17;

/// RN holds for sciExp(δ) + k < RN_SCI_EXP (valid through −36, fails at −35).
const RN_SCI_EXP: i64 = -35;

const LOGP1_BASE_E: i64 = 0;
const LOGP1_BASE_2: i64 = 2;
const LOGP1_BASE_10: i64 = 10;

// MARK: - lnp1 / log2p1 / log10p1 ladders

pub fn d128_lnp1_tte(x: D128) D128 {
    return d128_lnp1_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_lnp1_rnd(x: D128, rnd: Round) D128 {
    return d128_lnp1_rnd_ctxnull(x, rnd, null);
}
pub fn d128_lnp1_ctx(x: D128, ctx: *Context) D128 {
    return d128_lnp1_rnd_ctxnull(x, ctx.round, ctx);
}
/// IEEE 754-2019 Section 9.2 lnp1(x) = ln(1 + x), computed in D48 with one
/// final rounding: accurate for x near 0, where ln(1 + x) composed in
/// decimal128 loses digits. Correctly rounded, except within the documented
/// 1-ulp gap (CrossPlatformArchitecture.md, "Transcendental accuracy").
pub fn d128_lnp1_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_lnp1_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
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
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            return x; // expm1(±0) = ±0
        }
        return expM1FNZ(x, rounding, ctxnull);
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
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            return x; // exp10m1(±0) = ±0
        }
        return exp10M1FNZ(x, rounding, ctxnull);
    }
    return expM1NonFinite(x, ctxnull);
}

// MARK: - Special values (IEEE 754-2019 §9.2, LP-6)

/// Log family: -1 -> -inf with divideByZero; below -1 (and -inf) -> invalid; +inf -> +inf.
fn logP1Dispatch(x: D128, base: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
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
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .LOG_OF_NEG_NUMBER, d.D128_QNAN0);
    }
    return d.D128_POS_INFINITY;
}

/// Exp family: +inf -> +inf, -inf -> -1 exactly, NaN propagates.
fn expM1NonFinite(x: D128, ctxnull: ?*Context) D128 {
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    return if (d.d128_signFlag(x)) d.d128_fromInt64(-1) else d.D128_POS_INFINITY;
}

// MARK: - Log family

/// ln(1 + x) / ln(base) for a finite non-zero x > -1.
fn logP1FNZ(x: D128, base: i64, rounding: Round, ctxnull: ?*Context) D128 {
    const xd = logd48.d48_fromD128(x, d.d128_signFlag(x));
    const series = d.d128_sciExp(x) < SERIES_SCI_EXP;
    const t = if (series) d48mod.D48_ZERO else d48addsub.d48_add(lc.D48_ONE, xd); // 1 + x, kernel path only
    const l = if (series) pownm.d48_log1pSeries(xd) else logd48.d48_logMagnitude(t, false);
    if (base == LOGP1_BASE_E) {
        // The kernel path has no rule after it, so (as ln) it skips the test.
        if (series and decide.d48_ambiguous48(l, E_SERIES_D48)) {
            if (d.d128_sciExp(x) < decide.TINY_SCI_EXP) {
                return nudgeD128(x, false, rounding, ctxnull); // x − x²/2: x nudged down
            }
            if (secondOrder(x, false, rounding, ctxnull)) |r| {
                return r;
            }
        }
        return decide.d48_forceInexact(decide.finalizeD48_ctxnull(l, rounding, ctxnull), ctxnull);
    }
    const r = d48div.d48_divide(l, if (base == LOGP1_BASE_10) lc.D48_LN10 else lc.D48_LN_TABLE[2]);
    // The series path has no rule (x/ln2, x/ln10 are irrational): only the kernel
    // path runs the test.
    if (!series and decide.d48_ambiguous48(r, u320m.add_320_320x320(E_LOG_D48, U320.fromDw0(1)))) {
        if (d.d128_sciExp(x) < 34) {
            // 1 + x is exact (t); every exact case is below 10^34.
            if (logP1ExactPower(t, base)) |k| {
                return d.d128_fromInt64(k);
            }
        } else if ((base == LOGP1_BASE_10) and logm.isExactPowerOf10(x)) {
            // RP: log10(10^k + 1) = k + 1/(10^k·ln10) − …: k nudged up.
            return decide.d48_nudge_320(false, 0, U320.fromDw0(d.d128_sciExp(x)), true, rounding, ctxnull);
        }
    }
    return decide.d48_forceInexact(decide.finalizeD48_ctxnull(r, rounding, ctxnull), ctxnull);
}

/// k if the exact t = 1 + x is base^k (base 2 or 10, k != 0), else null.
fn logP1ExactPower(t: D48, base: i64) ?i64 {
    var c = d48mod.d48_u320(t);
    var q = d48mod.d48_qExp(t);
    while (true) {
        const qr = recip.divPow10_q320res_320_recipmul_1(c);
        if (qr.residue != residue.RESIDUE_EXACT) {
            break;
        }
        c = qr.quot();
        q += 1;
    }
    if ((c.dw2() | c.dw3() | c.dw4()) != 0) {
        return null; // c' >= 2^128: neither 1, 2^k (k <= 112) nor 5^k (k <= 34)
    }
    const u: u128 = arith.fromLoHi_128_64x64(c.dw0(), c.dw1()).v;
    if (base == LOGP1_BASE_10) {
        return if ((u == 1) and (q != 0)) q else null;
    }
    if (q == 0) {
        // t = c': a power of two other than 1
        return if ((u != 1) and ((u & (u - 1)) == 0)) @as(i64, @ctz(u)) else null;
    }
    if ((q > 0) or (q < -34)) {
        return null; // c'·10^q has a factor 5; 2^k needs k >= −34
    }
    var p: u128 = 1; // t = 2^q = 5^−q · 10^q; 5^34 < 2^80
    var i: i64 = 0;
    while (i < -q) : (i += 1) {
        p *= 5;
    }
    return if (u == p) q else null;
}

// MARK: - Exp family

/// expm1(x) = x*sum x^(k-1)/k!, Horner in D48 (D48_EXPM1_WEIGHTS, 9 terms): 48 digits
/// relative to x for |x| < 10^-5.
pub fn d48_expm1Series(x: D48) D48 {
    const w = &ec.D48_EXPM1_WEIGHTS;
    var acc = w[w.len - 1];
    var k: usize = w.len - 1;
    while (k > 0) {
        k -= 1;
        acc = d48fma.d48_fma(acc, x, w[k]);
    }
    return d48mod.d48_multiply(acc, x);
}

/// e^x - 1 for a finite non-zero x.
fn expM1FNZ(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const neg = d.d128_signFlag(x);
    const sci = d.d128_sciExp(x);
    if (!neg and (sci >= 6)) {
        return finalize.finalizeOverflow_ctxnull(false, rounding, ctxnull);
    }
    if (neg and (sci >= 2)) {
        return minusOnePlusTiny(rounding, ctxnull); // x <= −100: e^x < 10^-43
    }
    if (sci < SERIES_SCI_EXP) {
        const r = d48_expm1Series(logd48.d48_fromD128(x, neg));
        if (decide.d48_ambiguous48(r, E_SERIES_D48)) {
            if (sci < decide.TINY_SCI_EXP) {
                return nudgeD128(x, true, rounding, ctxnull); // x + x²/2: x nudged up
            }
            if (secondOrder(x, true, rounding, ctxnull)) |v| {
                return v;
            }
        }
        return decide.d48_forceInexact(decide.finalizeD48_ctxnull(r, rounding, ctxnull), ctxnull);
    }
    return expM1Kernel(expd48.expScaled_d48(x), null, rounding, ctxnull);
}

/// 10^x - 1 for a finite non-zero x.
fn exp10M1FNZ(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (powm.d128_isExactIntegral(x)) {
        return exp10M1Integer(x, rounding, ctxnull);
    }
    const neg = d.d128_signFlag(x);
    const xd = logd48.d48_fromD128(x, neg);
    if (!neg and (d48cmp.d48_cmpMag(xd, D48_EXP10M1_OVERFLOW) > 0)) {
        return finalize.finalizeOverflow_ctxnull(false, rounding, ctxnull); // x > 6200
    }
    if (neg and (d48cmp.d48_cmpMag(xd, D48_EXP10M1_MINUS_ONE) > 0)) {
        return minusOnePlusTiny(rounding, ctxnull); // x < −50
    }
    if (d.d128_sciExp(x) < SERIES_SCI_EXP) {
        // u = x·ln10 is irrational: no rule applies, so no ambiguity test.
        const r = d48_expm1Series(d48mod.d48_multiply(xd, lc.D48_LN10));
        return decide.d48_forceInexact(decide.finalizeD48_ctxnull(r, rounding, ctxnull), ctxnull);
    }
    return expM1Kernel(expd48.exp10Scaled_d48(xd), xd, rounding, ctxnull);
}

/// r = S - 1 for the kernel's S = z*10^n, rounded once. The bound scales with
/// the digits the subtraction cancels: E_EXP_D48*10^max(0, sciExp(S) - sciExp(r))
/// + 1 units of r's 48th digit. `xd` is exp10m1's argument (for RN), nil for expm1.
fn expM1Kernel(s: expd48.Scaled, xdOpt: ?D48, rounding: Round, ctxnull: ?*Context) D128 {
    const bigS = d48mod.d48_fromSignQExp_64x64x64(false, d48mod.d48_qExp(s.z) + s.n, s.z.coeffDw0, s.z.coeffDw1, s.z.coeffDw2);
    const r = d48addsub.d48_subtract(bigS, lc.D48_ONE);
    const shift = @max(0, d48mod.d48_sciExp(bigS) - d48mod.d48_sciExp(r));
    const e = u320m.add_320_320x320(mulm.mulPow10_320(expd48.E_EXP_D48, shift), U320.fromDw0(1));
    if (decide.d48_ambiguous48(r, e)) {
        if (d48mod.d48_sciExp(bigS) < decide.TINY_SCI_EXP) {
            return minusOnePlusTiny(rounding, ctxnull);
        }
        if (xdOpt) |xd| {
            if (nearNegativeInteger(xd, rounding, ctxnull)) |v| {
                return v;
            }
        }
    }
    return decide.d48_forceInexact(decide.finalizeD48_ctxnull(r, rounding, ctxnull), ctxnull);
}

/// exp10m1's integer exit (LP-4): 10^k - 1 exact for |k| <= 34 (99...9 at exponent
/// 0, -0.99...9 at exponent k); 10^k nudged down for k >= 35; -1 nudged up for
/// k <= -35. Never through D48: for |k| >= 48 the D48 10^k - 1 is rounded.
fn exp10M1Integer(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const neg = d.d128_signFlag(x);
    const k: i64 = if (d.d128_sciExp(x) >= 10)
        (if (neg) -1_000_000_000 else 1_000_000_000)
    else
        d48round.d48_toLongOrMin(logd48.d48_fromD128(x, neg));
    if (k > 6145) {
        return finalize.finalizeOverflow_ctxnull(false, rounding, ctxnull);
    }
    if (k > 34) {
        return decide.d48_nudge_320(false, k, U320.fromDw0(1), false, rounding, ctxnull);
    }
    if (k < -34) {
        return minusOnePlusTiny(rounding, ctxnull);
    }
    const nines = U128{ .v = arith.fromLoHi_128_64x64(tables.pow10_128_dw0(@intCast(@abs(k))), tables.pow10_128_dw1(@intCast(@abs(k)))).v - 1 };
    return if (k > 0) D128.from_sign_qexp_coeff(false, 0, nines) else D128.from_sign_qexp_coeff(true, k, nines);
}

/// RN (Section 3): exp10m1 at x = k + delta, k = round(x) in [-34, -1], sciExp(delta) + k <
/// RN_SCI_EXP: 10^x - 1 = (10^k - 1) + 10^k*(10^delta - 1), whose second term is below
/// D48's resolution; the result is 10^k - 1 nudged by delta's sign. nil otherwise.
fn nearNegativeInteger(xd: D48, rounding: Round, ctxnull: ?*Context) ?D128 {
    if (!d48mod.d48_signFlag(xd)) {
        return null;
    }
    const kd = d48round.d48_roundToIntegralTiesToAway(xd);
    const k = d48round.d48_toLongOrMin(kd);
    if ((k < -34) or (k > -1)) {
        return null;
    }
    const delta = d48addsub.d48_subtract(xd, kd); // exact: x has at most 34 digits
    if (d48mod.d48_isZero(delta) or (d48mod.d48_sciExp(delta) + k >= RN_SCI_EXP)) {
        return null;
    }
    const nines = u320m.sub_320_320x320(mulm.mulPow10_320(U320.fromDw0(1), -k), U320.fromDw0(1));
    return decide.d48_nudge_320(true, k, nines, !d48mod.d48_signFlag(delta), rounding, ctxnull);
}

// MARK: - Shared rules

/// -1 + tiny (Inexact): e^x or 10^x below every rounding step of -1.
fn minusOnePlusTiny(rounding: Round, ctxnull: ?*Context) D128 {
    return decide.d48_nudge_320(true, 0, U320.fromDw0(1), true, rounding, ctxnull);
}

/// The decimal128 x nudged toward +inf (`up`) or -inf: the tiny rules.
fn nudgeD128(x: D128, up: bool, rounding: Round, ctxnull: ?*Context) D128 {
    const c = d.d128_u128(x);
    return decide.d48_nudge_320(d.d128_signFlag(x), d.d128_qExp(x), U320.new(c.dw0(), c.dw1(), 0, 0, 0), up, rounding, ctxnull);
}

/// R2 (Section 3), lnp1 / expm1 series path, TINY_SCI_EXP <= sciExp(x) < R2_SCI_EXP, x of
/// at most 8 significant digits: v2 = x -/+ x^2/2 (lnp1 -, expm1 +), exact, nudged
/// toward x's sign (the x^3 term has x's sign in both). Only such x can put v2 on
/// a decimal128 point or midpoint. nil when the gate fails.
fn secondOrder(x: D128, isExpm1: bool, rounding: Round, ctxnull: ?*Context) ?D128 {
    if (d.d128_sciExp(x) >= R2_SCI_EXP) {
        return null;
    }
    var c = d.d128_u128(x).v;
    var q = d.d128_qExp(x);
    while (c % 10 == 0) {
        c /= 10;
        q += 1;
    }
    if (c >= 100_000_000) {
        return null;
    }
    // x = c·10^q, x²/2 = 5c²·10^(2q−1): v2 = ±(c·10^(1−q) ± 5c²)·10^(2q−1), with
    // 1 − q = digitLen(c) − sciExp(x) <= 8 + 35, so the lead stays below 10^51.
    const lead = mulm.mulPow10_320(U320.fromDw0(@intCast(c)), 1 - q);
    const half = U320.fromDw0(@intCast(5 * c * c)); // 5c² < 5·10^16
    const neg = d.d128_signFlag(x);
    const mag = if (isExpm1 != neg) u320m.add_320_320x320(lead, half) else u320m.sub_320_320x320(lead, half);
    return decide.d48_nudge_320(neg, 2 * q - 1, mag, !neg, rounding, ctxnull);
}
