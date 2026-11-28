//! IEEE 754-2019 Section 9.2 rootn(x, n) = x^(1/n) for integer n != 0. When |n| is a
//! power of two, take sqrt repeatedly (then the reciprocal for n < 0): in D48 with one
//! final round when that is two or more steps, as single D128 operations for n = 2 and
//! n = +-1. Otherwise 10^(log10|x| / n) in D48, rounded once with the result's sign
//! (rootnGeneral_d48). Correctly rounded except in the documented 1-ulp gap near 1 in
//! directed modes (CrossPlatformArchitecture.md Section 12, "Transcendental Accuracy").
//!
//! In Zig: n is i64 and every value of it is valid (D48ZigWorkOrder.md Z-8): |n| is u64,
//! so n = minInt(i64) gives shifts = 63, and rootnExact's exponent arithmetic
//! (q * 2^shifts) is i128.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const forMagnitude = @import("round.zig").forMagnitude;
const nc = @import("d128_non_computational.zig");
const divmod = @import("d128_arith_div.zig");
const sqrtmod = @import("d128_sqrt.zig");
const expd48 = @import("d128_exp_d48.zig");
const finalize = @import("finalize.zig");
const residue = @import("../primitive/residue.zig");
const d48round = @import("d48_round_to_integral.zig");
const U256 = @import("../primitive/u256.zig").U256;
const u320m = @import("../primitive/u320.zig");
const mulm = @import("../primitive/u320_mul.zig");
const verify = @import("../verify.zig").verify;
const d48mod = @import("d48.zig");
const d48div = @import("d48_div.zig");
const d48sqrt = @import("d48_sqrt.zig");
const logd48 = @import("d128_log_d48.zig");
const decide = @import("d48_decide.zig");
const U128 = @import("../primitive/u128.zig").U128;
const U320 = @import("../primitive/u320.zig").U320;

pub fn d128_rootn_tte(x: D128, n: i64) D128 {
    return d128_rootn_rnd_ctxnull(x, n, Round.ROUND_TIES_TO_EVEN, null);
}

pub fn d128_rootn_rnd(x: D128, n: i64, rnd: Round) D128 {
    return d128_rootn_rnd_ctxnull(x, n, rnd, null);
}

pub fn d128_rootn_ctx(x: D128, n: i64, ctx: *Context) D128 {
    return d128_rootn_rnd_ctxnull(x, n, ctx.round, ctx);
}

/// IEEE 754-2019 Section 9.2 rootn(x, n) = x^(1/n) for integer n != 0.
/// Correctly rounded, except within the documented 1-ulp gap
/// (CrossPlatformArchitecture.md, "Transcendental accuracy").
pub fn d128_rootn_rnd_ctxnull(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_rootn_rnd_ctxnull(x, n, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (n == 0) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .ROOTN_BAD_ARGS, d.D128_QNAN0);
    }
    const xSign = d.d128_signFlag(x);
    const nIsOdd = (n & 1) != 0;

    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            const resultSign = nIsOdd and xSign;
            if (n < 0) {
                return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, resultSign);
            }
            return d.d128_zero(resultSign, 0);
        }
        if (xSign and !nIsOdd) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .ROOTN_BAD_ARGS, d.D128_QNAN0); // even root of negative
        }
        return rootnFNZ(x, n, rounding, ctxnull);
    }
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    if (xSign and nIsOdd) {
        return if (n < 0) d.d128_zero(true, 0) else d.D128_NEG_INFINITY;
    }
    if (xSign) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .ROOTN_BAD_ARGS, d.D128_QNAN0); // −inf, even n
    }
    return if (n < 0) d.d128_zero(false, 0) else d.D128_POS_INFINITY; // +inf
}

fn rootnFNZ(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    // |n| as an unsigned magnitude (defined for minInt(i64)).
    const nAbs: u64 = @abs(n);

    if (@popCount(nAbs) == 1) {
        // |n| a power of two: sqrt applied `shifts` times.
        const shifts: i64 = @ctz(nAbs);
        // When the D128 path below would round more than once (two or more sqrt
        // steps, or a sqrt followed by 1/z), run the whole chain in D48 and round
        // once. n = 2 and n = ±1 stay single D128 operations.
        const steps = shifts + @intFromBool(n < 0);
        if (steps >= 2) {
            return rootnChain_d48(x, shifts, n < 0, rounding, ctxnull);
        }
        var z = x;
        var i: i64 = 0;
        while (i < shifts) : (i += 1) {
            z = if (i == shifts - 1) sqrtmod.d128_sqrt_rnd_ctxnull(z, rounding, ctxnull) else sqrtmod.d128_sqrt_tte(z);
        }
        if (n < 0) {
            z = divmod.d128_divide_rnd_ctxnull(D128_ROOTN_ONE, z, rounding, ctxnull);
        }
        return z;
    }

    return rootnGeneral_d48(x, n, rounding, ctxnull);
}

/// x^(1/n) for |n| >= 3 not a power of two (x < 0 only for odd n): 10^u with
/// u = log10|x| / n in D48 -- n is exact and 1/n is never formed, so no rounded
/// exponent gets magnified by |ln(result)| -- rounded once with the result's
/// sign. |u| <= 2,059, so 10^u never over- or underflows and keeps about 8 guard
/// digits (pow's bound). An integer u, or a result too close to a rounding
/// boundary, goes to the exact rule; then the tiny rule; anything left is rounded
/// as is: the documented 1-ulp gap near 1.
fn rootnGeneral_d48(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    const sign = d.d128_signFlag(x);
    const u = d48div.d48_divide(logd48.d48_logMagnitude(logd48.d48_fromD128(x, false), true), d48mod.d48_fromInt32(n));
    const l = d48round.d48_toLongOrMin(u);
    if (l != std.math.minInt(i64)) {
        // 10^u is a power of ten (rootn(1000, 3) = 10): exact iff (10^u)^n == |x|.
        if (rootnExactGeneral(x, n, 1, l, rounding, ctxnull)) |r| {
            return r;
        }
        const r = finalize.finalize_128_ctxnull(sign, l, U128{ .v = 1 }, residue.RESIDUE_EXACT, rounding, ctxnull);
        return decide.d48_forceInexact(r, ctxnull);
    }
    const s = expd48.exp10Scaled_d48(u);
    const uMag = mulm.mulPow10_320(U320.fromDw0(1000), @max(0, d48mod.d48_sciExp(u) + 1));
    if (expd48.ambiguousScaled(s, u320m.add_320_320x320(expd48.E_EXP_D48, uMag))) {
        // An exact root lands on a 34-digit point: test the ties-to-even candidate.
        const c = d48mod.d48_u320(s.z);
        const candidate = finalize.finalize_256_ctxnull(false, d48mod.d48_qExp(s.z) + s.n, U256.new(c.dw0(), c.dw1(), c.dw2(), 0), residue.RESIDUE_EXACT, Round.ROUND_TIES_TO_EVEN, null);
        if (d.d128_isFNZ(candidate)) {
            if (rootnExactGeneral(x, n, d.d128_u128(candidate).v, d.d128_qExp(candidate), rounding, ctxnull)) |r| {
                return r;
            }
        }
        if (d48mod.d48_sciExp(u) < decide.TINY_SCI_EXP - 1) {
            // 10^u = 1 ± tiny, decided by u's sign; the magnitude rounds in the
            // mode that gives the signed result the caller's rounding.
            const r = decide.d48_onePlusTiny(!d48mod.d48_signFlag(u), forMagnitude(rounding, sign), ctxnull);
            return decide.d48_forceInexact(if (sign) nc.d128_negate(r) else r, ctxnull);
        }
    }
    return expd48.finalizeScaled(sign, s.z, s.n, rounding, ctxnull);
}

/// If y = cy*10^qy is exactly |x|^(1/n), return +/-y at the exponent nearest the
/// preferred floor(Q(x)/n) (RootnGeneralNWorkOrder.md RN-3); nil otherwise. Integers
/// only, with x and y stripped of trailing zeros: n > 0 needs qx = n*qy and
/// cy^n = cx (cx < 10^34, so the power is abandoned once it passes cx); n < 0
/// needs cx*cy^|n| = 10^k with k = n*qy - qx, so both coefficients are 2^a*5^b
/// and it reduces to exponent arithmetic.
fn rootnExactGeneral(x: D128, n: i64, cy: u128, qy: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    const ys = stripTens(cy, qy);
    const xs = stripTens(d.d128_u128(x).v, d.d128_qExp(x));
    const nqy = std.math.mul(i64, n, ys.q) catch return null;
    if (n > 0) {
        if (nqy != xs.q) {
            return null;
        }
        var p: u128 = 1;
        if (ys.c != 1) {
            var j: i64 = 0;
            while (p < xs.c) : (j += 1) { // ys.c >= 2: at most 113 rounds
                p = std.math.mul(u128, p, ys.c) catch return null;
            }
            if (j != n) {
                return null;
            }
        }
        if (p != xs.c) {
            return null;
        }
    } else {
        const k = std.math.sub(i64, nqy, xs.q) catch return null;
        const fyOpt = twoFive(ys.c);
        const fxOpt = twoFive(xs.c);
        if ((fyOpt == null) or (fxOpt == null)) {
            return null;
        }
        const fy = fyOpt.?;
        const fx = fxOpt.?;
        // cx·cy^m = 2^(fx.a + m·fy.a) · 5^(fx.b + m·fy.b); both exponents must be k.
        const m: u64 = @abs(n);
        var a = fx.a;
        var b = fx.b;
        if (ys.c != 1) {
            if (m > 400) {
                return null; // cy >= 2: cy^m would dwarf any 10^k in range
            }
            a += @as(i64, @intCast(m)) * fy.a;
            b += @as(i64, @intCast(m)) * fy.b;
        }
        if ((a != k) or (b != k)) {
            return null;
        }
    }
    const q = d.d128_qExp(x);
    var preferred = @divTrunc(q, n);
    if ((@rem(q, n) != 0) and ((q < 0) != (n < 0))) {
        preferred -= 1; // ⌊Q(x)/n⌋
    }
    return decide.d48_exactWithPreferred(d.d128_signFlag(x), U128{ .v = ys.c }, ys.q, preferred, rounding, ctxnull);
}

/// x^(+/-1/2^shifts) for x > 0 over D48, rounded once. The boundary test gates the
/// exactness check (rootnExact); a result it doesn't decide is rounded as is, and
/// is inexact. Error bound: each sqrt halves the error so far and adds 1/2 ulp (< 1
/// ulp in total), 1/z adds 1/2: under 1.5 units; 40 leaves wide slack.
fn rootnChain_d48(x: D128, shifts: i64, invert: bool, rounding: Round, ctxnull: ?*Context) D128 {
    var z = logd48.d48_fromD128(x, false);
    var j: i64 = 0;
    while (j < shifts) : (j += 1) {
        z = d48sqrt.d48_sqrt(z);
    }
    if (invert) {
        z = d48div.d48_divide(d48mod.d48_fromInt32(1), z);
    }
    if (decide.d48_ambiguous(d48mod.d48_u320(z), d48mod.d48_qExp(z), U320.fromDw0(40))) {
        // Near a boundary. An exact root lands on a 34-digit point: check it exactly.
        const candidate = decide.finalizeD48_ctxnull(z, Round.ROUND_TIES_TO_EVEN, null);
        if (rootnExact(x, shifts, invert, candidate, rounding, ctxnull)) |exact| {
            return exact;
        }
    }
    // Not exact (an exact root is always ambiguous, and rootnExact found it).
    return decide.d48_forceInexact(decide.finalizeD48_ctxnull(z, rounding, ctxnull), ctxnull);
}

/// (c, q) with c free of trailing zeros: the same value c*10^q.
fn stripTens(cIn: u128, qIn: i64) struct { c: u128, q: i64 } {
    var c = cIn;
    var q = qIn;
    while ((c != 0) and (c % 10 == 0)) {
        c /= 10;
        q += 1;
    }
    return .{ .c = c, .q = q };
}

/// c = 2^a * 5^b exactly, or nil.
fn twoFive(cIn: u128) ?struct { a: i64, b: i64 } {
    const a: i64 = @ctz(cIn);
    var c = cIn >> @intCast(a);
    var b: i64 = 0;
    while (c % 5 == 0) {
        c /= 5;
        b += 1;
    }
    return if (c == 1) .{ .a = a, .b = b } else null;
}

/// If y = candidate is exactly x^(+/-1/2^shifts), return it at the exponent
/// closest to the preferred one the D128 chain would give (sqrt: floor(Q/2) per step;
/// 1/z: -Q(z)). Exact test in integers: y^(2^s) == x, or y^(2^s)*x == 1.
///
/// y^(2^s) == x needs the power to equal x's coefficient (< 2^113), so it is
/// computed in U128 and abandoned on overflow; y^(2^s)*x = 10^k needs both
/// stripped coefficients to be 2^a*5^b, which reduces it to exponent arithmetic.
fn rootnExact(x: D128, shifts: i64, invert: bool, candidate: D128, rounding: Round, ctxnull: ?*Context) ?D128 {
    if (!d.d128_isFNZ(candidate)) {
        return null;
    }
    const ys = stripTens(d.d128_u128(candidate).v, d.d128_qExp(candidate));
    const xs = stripTens(d.d128_u128(x).v, d.d128_qExp(x));
    // ys.q · 2^shifts, shifts <= 63 (|n| <= 2^63). An exact root has |ys.q · 2^shifts|
    // within a few thousand, so a product that doesn't fit i64 is not exact: `<<` would
    // drop its high bits silently, hence the round-trip check.
    const sh: u6 = @intCast(shifts);
    const qPow = ys.q << sh;
    if ((qPow >> sh) != ys.q) {
        return null;
    }
    if (!invert) {
        var p = ys.c;
        var j: i64 = 0;
        while (j < shifts) {
            const t = @mulWithOverflow(p, p);
            if (t[1] != 0) {
                return null;
            }
            p = t[0];
            j += 1;
        }
        if ((p != xs.c) or (qPow != xs.q)) {
            return null;
        }
    } else {
        // y^(2^s) · x = P·c_x · 10^(qPow + q_x) must equal 1.
        const qSum = @addWithOverflow(qPow, xs.q);
        if (qSum[1] != 0) {
            return null;
        }
        const k = @subWithOverflow(@as(i64, 0), qSum[0]);
        if (k[1] != 0) {
            return null;
        }
        if ((k[0] < 0) or (k[0] > 231)) {
            return null;
        }
        const fyOpt = twoFive(ys.c);
        const fxOpt = twoFive(xs.c);
        if ((fyOpt == null) or (fxOpt == null)) {
            return null;
        }
        const fy = fyOpt.?;
        const fx = fxOpt.?;
        // fy.a, fy.b <= 113 (cy < 2^113): past k <= 231 once shifted, unless they are 0.
        const ya = fy.a << sh;
        const yb = fy.b << sh;
        if (((ya >> sh) != fy.a) or ((yb >> sh) != fy.b)) {
            return null;
        }
        const a = @addWithOverflow(ya, fx.a);
        const b = @addWithOverflow(yb, fx.b);
        if ((a[1] != 0) or (b[1] != 0) or (a[0] != k[0]) or (b[0] != k[0])) {
            return null;
        }
    }
    var preferred = d.d128_qExp(x);
    var j: i64 = 0;
    while (j < shifts) : (j += 1) {
        preferred = @divFloor(preferred, 2);
    }
    if (invert) {
        preferred = -preferred;
    }
    return decide.d48_exactWithPreferred(false, U128{ .v = ys.c }, ys.q, preferred, rounding, ctxnull);
}

// MARK: - Tests

const print = @import("d128_print.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");
const D128_ROOTN_ONE = d.d128_fromInt64(1);
