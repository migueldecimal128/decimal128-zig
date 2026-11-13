//! IEEE 754-2019 §9.2 pown(x, n): x raised to a signed integer power. Left-to-
//! right binary exponentiation in the 48-digit D48 domain with a single final
//! round (n >= 3 and n <= -2; n <= -2 first tries the exact 2^a / 5^b rule), exact
//! fast paths for n in {0, ±1, 2} and |x| in {1, 10}, plus the special classes.
//! Correctly rounded except in the documented 1-ulp gap for bases very close to
//! 1 in directed modes (CrossPlatformArchitecture.md §12).
//!
//! n is i64 and every value of it is valid (D48ZigWorkOrder.md Z-8, Rust R-9):
//! |n| is taken as u64 (`@abs`) and every product with n is formed in i128, so
//! n = minInt(i64) follows the rules (overflow / full underflow / ±1) instead of
//! overflowing. For |n| > 2^31 the result comes from pown_largeN's log route,
//! whose error does not grow with n (PownLargeNWorkOrder.md).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const finalize = @import("finalize.zig");
const compare = @import("d128_arith_compare.zig");
const divmod = @import("d128_arith_div.zig");
const mul = @import("d128_arith_mul.zig");
const tables = @import("../primitive/primitive_tables.zig");
const verify = @import("../verify.zig").verify;
const d48mod = @import("d48.zig");
const logd48 = @import("d128_log_d48.zig");
const d48div = @import("d48_div.zig");
const D48 = d48mod.D48;
const decide = @import("d48_decide.zig");
const U128 = @import("../primitive/u128.zig").U128;
const U320 = @import("../primitive/u320.zig").U320;
const addsub48 = @import("d48_addsub.zig");
const d48fma = @import("d48_fma.zig");
const lc = @import("d48_log_constants.zig");
const expd48 = @import("d128_exp_d48.zig");

const POWN_QEXP_OVER: i64 = 6200;
const POWN_QEXP_UNDER: i64 = -6250;

pub fn d128_pown_tte(x: D128, n: i64) D128 {
    return d128_pown_rnd_ctxnull(x, n, Round.ROUND_TIES_TO_EVEN, null);
}

pub fn d128_pown_rnd(x: D128, n: i64, rnd: Round) D128 {
    return d128_pown_rnd_ctxnull(x, n, rnd, null);
}

pub fn d128_pown_ctx(x: D128, n: i64, ctx: *Context) D128 {
    return d128_pown_rnd_ctxnull(x, n, ctx.round, ctx);
}

pub fn d128_pown_rnd_ctxnull(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            return pownZER(x, n, ctxnull);
        }
        return pownFNZ(x, n, rounding, ctxnull);
    }
    if (d.d128_isNAN(x)) {
        if (n == 0 and d.d128_isQNAN(x)) {
            return d.d128_fromInt64(1);
        }
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    return pownINF(x, n);
}

fn pownINF(x: D128, n: i64) D128 {
    const resultSign = d.d128_signFlag(x) and ((n & 1) != 0);
    if (n > 0) {
        return d.d128_infinity(resultSign);
    }
    if (n < 0) {
        return d.d128_zero(resultSign, 0);
    }
    return d.d128_fromInt64(1);
}

fn pownZER(x: D128, n: i64, ctxnull: ?*Context) D128 {
    const resultSign = d.d128_signFlag(x) and ((n & 1) != 0);
    if (n > 0) {
        const pClamp: i64 = if (n < 9999) n else 9999;
        return d.d128_zero(resultSign, d.d128_qExp(x) * pClamp);
    }
    if (n < 0) {
        return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, resultSign);
    }
    return d.d128_fromInt64(1);
}

fn pownFNZ(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (n == 0) {
        return d.d128_fromInt64(1);
    }
    if (n == 1) {
        return x;
    }
    if (n == 2) {
        return mul.d128_square_rnd_ctxnull(x, rounding, ctxnull);
    }

    const negative = d.d128_signFlag(x) and ((n & 1) != 0);

    // |x| == 1: ±1 carrying the preferred exponent n·Q(x), clamped to [−33, 0]
    // (the product in i128: n may be minInt(i64)).
    if (compare.cmpMagFnzFnz(x, d.d128_fromInt64(1)) == 0) {
        const prod: i128 = @as(i128, n) * d.d128_qExp(x);
        return d128_oneWithQExp(negative, @intCast(std.math.clamp(prod, -33, 0)));
    }

    // |x| == 10: an exact power of ten.
    if (compare.cmpMagFnzFnz(x, d.d128_fromInt64(10)) == 0) {
        if (n > 6144) {
            return finalize.finalizeOverflow_ctxnull(negative, rounding, ctxnull);
        }
        if (n < -6176) {
            return finalize.finalizeUnderflowFullySwamped(negative, rounding, ctxnull);
        }
        const preferredQExpLong = n * d.d128_qExp(x); // |n| <= 6176 here
        var minPreferredQExp = n - 33;
        if (minPreferredQExp < -32) {
            minPreferredQExp = -32;
        }
        if (minPreferredQExp > 0) {
            minPreferredQExp = 0;
        }
        const preferredQExp = if (preferredQExpLong > minPreferredQExp) preferredQExpLong else minPreferredQExp;
        return tenPowN(negative, n, preferredQExp, rounding, ctxnull);
    }

    // |n| > 2^31: 10^(n·log1p(ε)/ln10) with ε = |x| − 1, whose error does not grow
    // with n (pown_largeN).
    if (@abs(n) > POWN_LARGE_N) {
        const eps = addsub48.d48_subtract(logd48.d48_fromD128(x, false), d48mod.d48_fromInt32(1));
        return pown_largeN(eps, n, negative, false, rounding, ctxnull);
    }

    // n <= -2: |x|^|n| and the reciprocal in D48, rounded once
    // (pownFNZ_negative_d48). n = -1 is a single correctly rounded divide, so it
    // keeps the D128 path below.
    if (n < -1) {
        return pownFNZ_negative_d48(x, @abs(n), rounding, ctxnull);
    }
    if (n < 0) {
        return divmod.d128_divide_rnd_ctxnull(d.d128_fromInt64(1), x, rounding, ctxnull);
    }
    return pownFNZ_powGE3(x, @intCast(n), rounding, ctxnull);
}

/// The ladder's first bit below |n|'s top bit (|n| >= 2), as u64.
fn ladderStartBit(m: u64) u64 {
    const top: u6 = @intCast(63 - @clz(m));
    return if (top == 0) 0 else @as(u64, 1) << (top - 1);
}

// Quantum-exponent guard band on the running D48 ladder value. D48 is a bare
// finite carrier with no infinity, so the ladder guards qExp: a value with
// qExp > OVER has magnitude >= 10^6200 and one with qExp < UNDER magnitude
// < 10^-6203, both unrepresentable in decimal128, so clamping never drops a
// representable result. The ladder magnitude is monotonic, so the first band
// crossing is terminal.

fn pownFNZ_powGE3(x: D128, n: u64, rounding: Round, ctxnull: ?*Context) D128 {
    verify(n >= 3, "");
    return pown_d48Positive(logd48.d48_fromD128(x, d.d128_signFlag(x)), n, pownPositiveExact(x, n), rounding, ctxnull);
}

// MARK: - large n (PownLargeNWorkOrder.md)

/// |n| above which pown and compound take the log route (LN-1). Up to it the D48
/// ladder's error, about |n|·5·10^-48, stays below 10^-38; past about 10^12 it
/// exceeds an ulp.
pub const POWN_LARGE_N: u64 = 1 << 31;

// MARK: - D48-base bodies (shared with compound, CompoundD48OnePlusXWorkOrder.md CX-2)

/// Left-to-right binary exponentiation m^n (n >= 1; n = 1 returns m) in the
/// 48-digit D48 domain. Stops at the first guard-band crossing and returns that
/// value: the caller tests d48_qExp against POWN_QEXP_OVER / POWN_QEXP_UNDER.
pub fn pown_d48Ladder(m: D48, n: u64) D48 {
    if (n == 1) {
        return m; // the top-bit shift needs n >= 2
    }
    var z = m;
    var bit = ladderStartBit(n);
    while (bit != 0) {
        z = d48mod.d48_square(z);
        if ((n & bit) != 0) {
            z = d48mod.d48_multiply(z, m);
        }
        if ((d48mod.d48_qExp(z) > POWN_QEXP_OVER) or (d48mod.d48_qExp(z) < POWN_QEXP_UNDER)) {
            return z;
        }
        bit = bit >> 1;
    }
    return z;
}

/// m^n for n >= 2 over D48, rounded once into decimal128. `exact` says the true
/// power is exact in decimal128 (pownPositiveExact): no exact rule gates the
/// ladder (an exact power never leaves 48 digits, so the ladder never rounded
/// it), so z is rounded as is -- the documented 1-ulp gap near 1. Its tail can
/// still fall below 48 digits and land z on a decimal128 point: Inexact comes
/// from the operands, not z.
pub fn pown_d48Positive(m: D48, n: u64, exact: bool, rounding: Round, ctxnull: ?*Context) D128 {
    verify(n >= 2, "");
    const resultSign = d48mod.d48_signFlag(m) and ((n & 1) != 0);
    const z = pown_d48Ladder(m, n);
    if (d48mod.d48_qExp(z) > POWN_QEXP_OVER) {
        return finalize.finalizeOverflow_ctxnull(resultSign, rounding, ctxnull);
    }
    if (d48mod.d48_qExp(z) < POWN_QEXP_UNDER) {
        return finalize.finalizeUnderflowFullySwamped(resultSign, rounding, ctxnull);
    }
    const r = decide.finalizeD48_ctxnull(z, rounding, ctxnull);
    return if (exact) r else decide.d48_forceInexact(r, ctxnull);
}

/// 1/m^absPow (absPow >= 1) over D48: ladder on absPow, one D48 divide 1/z, one
/// final rounding. The caller has already run the exact rule, so the result is
/// inexact. The guard bands are inverted: a huge z means 1/z fully underflows,
/// a tiny z means 1/z overflows.
pub fn pown_d48Negative(m: D48, absPow: u64, rounding: Round, ctxnull: ?*Context) D128 {
    verify(absPow >= 1, "");
    const resultSign = d48mod.d48_signFlag(m) and ((absPow & 1) != 0);
    const z = pown_d48Ladder(m, absPow);
    if (d48mod.d48_qExp(z) > POWN_QEXP_OVER) {
        return finalize.finalizeUnderflowFullySwamped(resultSign, rounding, ctxnull);
    }
    if (d48mod.d48_qExp(z) < POWN_QEXP_UNDER) {
        return finalize.finalizeOverflow_ctxnull(resultSign, rounding, ctxnull);
    }
    return decide.d48_forceInexact(decide.finalizeD48_ctxnull(d48div.d48_divide(d48mod.d48_fromInt32(1), z), rounding, ctxnull), ctxnull);
}

/// log1p(ε) for |ε| < 10^-5: ε·Σ (−1)^(k+1)·ε^(k−1)/k, Horner in D48. Ten terms
/// reach 48 digits relative to ε however small ε is; the general
/// d48_logMagnitude is only absolutely accurate near 1.
pub fn d48_log1pSeries(eps: D48) D48 {
    const w = &lc.D48_LOG1P_WEIGHTS;
    var acc = w[w.len - 1];
    var k: usize = w.len - 1;
    while (k > 0) {
        k -= 1;
        acc = d48fma.d48_fma(acc, eps, w[k]);
    }
    return d48mod.d48_multiply(acc, eps);
}

/// ±(1 + ε)^n for |n| > 2^31, rounded once: ε = |x| − 1 (pown) or x (compound),
/// exact in D48. |ε| >= 10^-5 certainly overflows or fully underflows; below it
/// z = n·log1p(ε)/ln10 has absolute error about 10^-43 for any finite result, so
/// 10^z keeps about 8 guard digits whatever n is. No exact rule applies (x^n is
/// exact here only for |x| ∈ {1, 10}, handled before), so a result too close to
/// a rounding boundary is rounded as is: the documented 1-ulp gap, which here
/// includes bases a few ulps from 1 in every mode (PownLargeNWorkOrder.md LN-6).
/// `tinyRule` (compound only, whose ε can be far below 10^-34): |z| < 10^-35
/// makes 10^z 1 ± tiny, decided by z's sign.
pub fn pown_largeN(eps: D48, n: i64, resultSign: bool, tinyRule: bool, rounding: Round, ctxnull: ?*Context) D128 {
    verify((@abs(n) > POWN_LARGE_N) and !d48mod.d48_isZero(eps), "");
    // |n·ln(1 + ε)| > 2·10^4: the magnitude exceeds 1 iff ε and n share a sign (LN-3).
    if (d48mod.d48_sciExp(eps) >= -5) {
        return if (d48mod.d48_signFlag(eps) == (n < 0))
            finalize.finalizeOverflow_ctxnull(resultSign, rounding, ctxnull)
        else
            finalize.finalizeUnderflowFullySwamped(resultSign, rounding, ctxnull);
    }
    const z = d48div.d48_divide(d48mod.d48_multiply(d48_log1pSeries(eps), d48mod.d48_fromInt32(n)), lc.D48_LN10);
    if (tinyRule and (d48mod.d48_sciExp(z) < decide.TINY_SCI_EXP)) {
        return decide.d48_forceInexact(decide.d48_onePlusTiny(!d48mod.d48_signFlag(z), rounding, ctxnull), ctxnull);
    }
    // z on an integer is a D48 accident (the true z is irrational): still Inexact.
    if (expd48.exp10Trivial(resultSign, z, rounding, ctxnull)) |t| {
        return decide.d48_forceInexact(t, ctxnull);
    }
    const s = expd48.exp10Scaled_d48(z);
    return expd48.finalizeScaled(resultSign, s.z, s.n, rounding, ctxnull);
}

const POW10_34: u128 = 10_000_000_000_000_000_000_000_000_000_000_000;

/// True if x^n (n >= 2) has at most 34 significant digits, i.e. is exact in
/// decimal128 before range limits: c'^n < 10^34 with c' the coefficient of x
/// stripped of trailing zeros (c' not a multiple of 10, so neither is c'^n).
fn pownPositiveExact(x: D128, n: u64) bool {
    return pown_positiveExactCoeff(d.d128_u128(x).v, n);
}

/// pownPositiveExact on a coefficient: c^n has at most 34 significant digits.
pub fn pown_positiveExactCoeff(cIn: u128, n: u64) bool {
    var c: u128 = cIn;
    while (c % 10 == 0) {
        c /= 10;
    }
    if (c == 1) {
        return true;
    }
    var p: u128 = 1;
    var i: u64 = 0;
    while (i < n) : (i += 1) { // c >= 2: at most 113 rounds before p >= 10^34
        const t = @mulWithOverflow(p, c);
        if ((t[1] != 0) or (t[0] >= POW10_34)) {
            return false;
        }
        p = t[0];
    }
    return true;
}

const POW5_U128: [56]u128 = blk: {
    var t: [56]u128 = undefined;
    var p: u128 = 1;
    var i: usize = 0;
    while (i < 56) {
        t[i] = p;
        if (i < 55) {
            p *= 5;
        }
        i += 1;
    }
    break :blk t;
};

fn saturate(v: i128) i64 {
    const lim: i128 = 1_000_000_000;
    return @intCast(@max(-lim, @min(lim, v)));
}

/// Exact 1/x^m (m >= 1) when it exists in decimal128, else null
/// Strip x's trailing zeros: x = c'·10^e.
/// 1/x^m is a terminating decimal iff c' = 2^a or 5^b (or 1), and fits 34 digits
/// iff a·m <= 48 (5^48 < 10^34) or b·m <= 112 (2^112 < 10^34). The result takes
/// the exponent closest to the preferred n·Q(x). m is |n| as u64 and every
/// product with it is i128 (Z-8).
fn pownNegativeExact(x: D128, m: u64, rounding: Round, ctxnull: ?*Context) ?D128 {
    return pown_negativeExactCoeff(d.d128_signFlag(x), d.d128_u128(x).v, d.d128_qExp(x), d.d128_qExp(x), m, rounding, ctxnull);
}

/// pownNegativeExact on a value ±c·10^qExp (m >= 1); an exact result takes the
/// exponent nearest −m·preferredBaseQExp (the base's quantum exponent before any
/// trailing zeros were stripped).
pub fn pown_negativeExactCoeff(xSign: bool, c: u128, qExp: i64, preferredBaseQExp: i64, m: u64, rounding: Round, ctxnull: ?*Context) ?D128 {
    const p2: u7 = @intCast(@ctz(c));
    const odd = c >> p2;
    // odd must be a power of five; 5^j has about 2.32·j bits.
    const bits: i64 = 128 - @as(i64, @clz(odd));
    var q5: i64 = -1;
    var j: i64 = @max(0, @divTrunc((bits - 1) * 3, 7) - 1);
    while ((j < 56) and (j <= @divTrunc((bits - 1) * 3, 7) + 2)) : (j += 1) {
        if (POW5_U128[@intCast(j)] == odd) {
            q5 = j;
            break;
        }
    }
    if (q5 < 0) {
        return null;
    }
    const t = @min(@as(i64, p2), q5);
    const a = @as(i64, p2) - t; // power of two left after stripping tens
    const b = q5 - t; // power of five left (a and b are not both > 0)
    const e: i128 = @as(i128, qExp) + t;
    const mi: i128 = m;
    var coeff: u128 = 1;
    var k: i128 = 0; // 1/x^m = coeff · 10^(−k − e·m)
    if (a > 0) {
        if (a * mi > 48) {
            return null;
        }
        coeff = POW5_U128[@intCast(a * mi)];
        k = a * mi;
    } else if (b > 0) {
        if (b * mi > 112) {
            return null;
        }
        coeff = @as(u128, 1) << @intCast(b * mi);
        k = b * mi;
    }
    const sign = xSign and ((m & 1) != 0);
    return decide.d48_exactWithPreferred(sign, U128{ .v = coeff }, saturate(-k - e * mi), saturate(-mi * preferredBaseQExp), rounding, ctxnull);
}

/// pown for n <= −2, absPow = |n| as u64: the exact rule, else pown_d48Negative.
fn pownFNZ_negative_d48(x: D128, n: u64, rounding: Round, ctxnull: ?*Context) D128 {
    verify(n >= 2, "");
    if (pownNegativeExact(x, n, rounding, ctxnull)) |exact| {
        return exact;
    }
    return pown_d48Negative(logd48.d48_fromD128(x, d.d128_signFlag(x)), n, rounding, ctxnull);
}

// ±1 carrying quantum exponent qExp (in [−33, 0]); coefficient is 10^(−qExp).
pub fn d128_oneWithQExp(sign: bool, qExp: i64) D128 {
    return D128.from_sign_qexp_coeff(sign, qExp, tables.pow10U128(-qExp));
}

fn tenPowN(sign: bool, n: i64, preferredQExp: i64, rounding: Round, ctxnull: ?*Context) D128 {
    const coeffExp = n - preferredQExp;
    if ((coeffExp <= 0) or (coeffExp > 33)) {
        return finalize.finalize_128_ctxnull(sign, n, tables.pow10U128(0), residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    return finalize.finalize_128_ctxnull(sign, preferredQExp, tables.pow10U128(coeffExp), residue.RESIDUE_EXACT, rounding, ctxnull);
}
// MARK: - Tests

const expect = std.testing.expect;

fn eq(dd: D128, sign: bool, coeff: u128) bool {
    return (d.d128_isNegative(dd) == sign) and (d.d128_u128(dd).v == coeff);
}

test "pown exact integer powers" {
    // 2^10 = 1024, 3^4 = 81, (-2)^3 = -8.
    try expect(d.d128_u128(d128_pown_tte(d.decimalFNZ_64x64(false, 0, 2, 0), 10)).v == 1024);
    try expect(d.d128_u128(d128_pown_tte(d.decimalFNZ_64x64(false, 0, 3, 0), 4)).v == 81);
    try expect(eq(d128_pown_tte(d.decimalFNZ_64x64(true, 0, 2, 0), 3), true, 8));
    // x^0 = 1, x^1 = x, x^2 = square.
    try expect(d.d128_u128(d128_pown_tte(d.decimalFNZ_64x64(false, 0, 5, 0), 0)).v == 1);
    try expect(d.d128_u128(d128_pown_tte(d.decimalFNZ_64x64(false, 0, 7, 0), 2)).v == 49);
}

test "pown negatives, tens, and specials" {
    // 2^-2 = 0.25.
    const q = d128_pown_tte(d.decimalFNZ_64x64(false, 0, 2, 0), -2);
    try expect(d.d128_u128(q).v == 25 and d.d128_qExp(q) == -2);
    // 10^5 = 100000 (exact power of ten path).
    try expect(d.d128_sciExp(d128_pown_tte(d.decimalFNZ_64x64(false, 0, 10, 0), 5)) == 5);
    // 0^3 = 0, 0^-1 = +inf (divByZero).
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    try expect(d.d128_isZER(d128_pown_tte(d.d128_zero(false, 0), 3)));
    try expect(d.d128_isINF(d128_pown_ctx(d.d128_zero(false, 0), -1, &ctx)) and ctx.isSet(.DIVISION_BY_ZERO));
    // inf^2 = inf, inf^0 = 1.
    try expect(d.d128_isINF(d128_pown_tte(d.D128_POS_INFINITY, 2)));
    try expect(d.d128_u128(d128_pown_tte(d.D128_POS_INFINITY, 0)).v == 1);
}
