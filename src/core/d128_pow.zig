//! IEEE 754-2019 Section 9.2 pow(x, y): x raised to a decimal power. Integer exponents
//! in i32 delegate to d128_pown; a larger integer y keeps x's sign iff y is odd
//! (powHugeIntegerY). The finite-nonzero transcendental core computes
//! x^y = exp10(y * log10(x)) entirely in the 48-digit D48 intermediate (a single final
//! round), with an integer exactness test for results that are exact decimals; an exact
//! result takes the GDAS preferred exponent floor(y * Q(x)), an inexact one keeps all 34
//! digits (IEEE 754-2019 Section 5.2). Correctly rounded except in the documented 1-ulp
//! gap for results very close to 1 in directed modes (CrossPlatformArchitecture.md
//! Section 12, "Transcendental Accuracy").

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const compare = @import("d128_arith_compare.zig");
const pown = @import("d128_pown.zig");
const toint = @import("d128_to_integral.zig");
const d48round = @import("d48_round_to_integral.zig");
const div_pow10 = @import("div_pow10.zig");
const d48mod = @import("d48.zig");
const logd48 = @import("d128_log_d48.zig");
const expd48 = @import("d128_exp_d48.zig");
const decide = @import("d48_decide.zig");
const U128 = @import("../primitive/u128.zig").U128;
const U320 = @import("../primitive/u320.zig").U320;
const u320m = @import("../primitive/u320.zig");
const mulm = @import("../primitive/u320_mul.zig");

const Q_MAX: i64 = 6111;
const Q_TINY: i64 = -6176;
const INT32_MIN: i64 = std.math.minInt(i32);
const INT32_MAX: i64 = std.math.maxInt(i32);

pub fn d128_pow_tte(x: D128, y: D128) D128 {
    return d128_pow_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}

pub fn d128_pow_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_pow_rnd_ctxnull(x, y, rnd, null);
}

pub fn d128_pow_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_pow_rnd_ctxnull(x, y, ctx.round, ctx);
}

/// IEEE 754-2019 Section 9.2 pow(x, y): x raised to a decimal power. An integer
/// y delegates to pown (or, beyond 32 bits, to powHugeIntegerY); the
/// finite-nonzero core computes x^y = 10^(y * log10(x)) in D48 with one final
/// rounding, then applies the GDAS preferred exponent floor(y * Q(x)).
/// Correctly rounded, except within the documented 1-ulp gap
/// (CrossPlatformArchitecture.md, "Transcendental accuracy").
pub fn d128_pow_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_pow_rnd_ctxnull(x, y, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d128_isExactIntegral(y)) {
        const n = toint.d128_toInt64TowardZero_ctxnull(y, null);
        if ((n > INT32_MIN) and (n <= INT32_MAX)) {
            return pown.d128_pown_rnd_ctxnull(x, n, rounding, ctxnull);
        }
        return powHugeIntegerY(x, y, rounding, ctxnull);
    }

    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        // pow(1, qNaN) = 1 with no exception (IEEE 754-2019 §9.2).
        if (d.d128_isFNZ(x) and !d.d128_signFlag(x) and d.d128_isQNAN(y) and (compare.cmpMagFnzFnz(x, D128_POW_ONE) == 0)) {
            return d.d128_fromInt64(1);
        }
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }

    if (d.d128_isZER(x)) {
        if (d.d128_isINF(y)) {
            return if (d.d128_signFlag(y)) d.D128_POS_INFINITY else d.d128_zero(false, 0);
        }
        return powZerFnz(y, ctxnull);
    }
    if (d.d128_isINF(x)) {
        if (d.d128_isINF(y)) {
            return powFnzInf(x, y);
        }
        return powInfFnz(y);
    }
    if (d.d128_isINF(y)) {
        return powFnzInf(x, y);
    }
    return powFnzFnz(x, y, rounding, ctxnull);
}

/// pow(x, y) for an integer y outside pown's i32 window (|y| >= 2^31): x's sign
/// survives iff y is odd (IEEE 754-2019 Section 9.2.1); +/-0 and +/-1 take pown's cohorts.
/// A finite non-zero |x| != 1 goes through powFromD48 with the result's sign; the
/// result is never an exact decimal128 (PowHugeIntegerExponentWorkOrder.md HY-3).
fn powHugeIntegerY(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    const neg = d.d128_signFlag(x) and d128_isOddIntegral(y);
    const yNeg = d.d128_signFlag(y);
    if (d.d128_isZER(x)) {
        if (yNeg) {
            return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, neg); // ±∞, divideByZero
        }
        return d.d128_zero(neg, d.d128_qExp(x) * 9999); // pownZER's cohort (clamped)
    }
    if (d.d128_isINF(x)) {
        return if (yNeg) d.d128_zero(neg, 0) else d.d128_infinity(neg);
    }
    // |x| == 1: pown's cohort, clamp(y·Q(x), −33, 0); |y| >= 2^31 and Q(x) <= 0.
    if (compare.cmpMagFnzFnz(x, D128_POW_ONE) == 0) {
        const q: i64 = if ((d.d128_qExp(x) < 0) and !yNeg) -33 else 0;
        return pown.d128_oneWithQExp(neg, q);
    }
    return powFromD48(x, y, 0, rounding, ctxnull, neg, true);
}

/// pow(+/-0, y), y finite non-integer. Sign is always positive (y can't be odd).
fn powZerFnz(y: D128, ctxnull: ?*Context) D128 {
    if (d.d128_signFlag(y)) {
        return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, false); // y<0 → +inf
    }
    return d.d128_zero(false, 0); // y>0 → +0
}

/// pow(+/-inf, y), y finite non-integer.
fn powInfFnz(y: D128) D128 {
    if (d.d128_signFlag(y)) {
        return d.d128_zero(false, 0); // y<0 → +0
    }
    return d.D128_POS_INFINITY; // y>0 → +inf
}

/// pow(x, +/-inf), x finite non-zero or +/-inf.
fn powFnzInf(x: D128, y: D128) D128 {
    if (d.d128_isFNZ(x) and (compare.cmpMagFnzFnz(x, D128_POW_ONE) == 0)) {
        return d.d128_fromInt64(1);
    }
    const xLessThanOne = d.d128_isFNZ(x) and (d.d128_sciExp(x) < 0);
    const yNeg = d.d128_signFlag(y);
    return if (xLessThanOne != yNeg) d.d128_zero(false, 0) else d.D128_POS_INFINITY;
}

fn powFnzFnz(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .POWER_OF_NEG_BASE_NON_INTEGER_EXPONENT, d.D128_QNAN0);
    }
    // GDAS preferred exponent ⌊y·Q(x)⌋, taken by exact results only.
    const preferred = powPreferredQExp(x, y);
    return powFromD48(x, y, preferred, rounding, ctxnull, false, false);
}

fn powPreferredQExp(x: D128, y: D128) i64 {
    const qX = d.d128_qExp(x);
    if (qX == 0) {
        return 0;
    }
    if (d.d128_sciExp(y) >= 5) {
        return if (d.d128_signFlag(y)) Q_TINY else Q_MAX;
    }
    // y·Q(x) is exact in D48 (34 + 5 digits).
    const prod = d48mod.d48_multiply(logd48.d48_fromD128(y, d.d128_signFlag(y)), d48mod.d48_fromInt32(qX));
    const floored = d48round.d48_roundToIntegralTowardNegative(prod);
    const l = d48round.d48_toLongOrMin(floored);
    return imax(imin(l, Q_MAX), Q_TINY);
}

/// pow(x, y) = 10^u, u = y*log10(x), over D48, rounded once. The D48 bound grows
/// with |u|: log10(x)'s relative error ~E_LOG_D48 units becomes an absolute error
/// |u|*1e-44 in u, a relative error ~= 2.3*|u|*1e-44 of 10^u: < 1000*|u| units.
/// An ambiguous result goes to the exact rules (powExact, then the tiny-argument
/// rule); one they don't decide is rounded as is (the documented 1-ulp gap).
/// `sign` is the result's sign (true only for a negative base to an odd huge
/// integer y). `integerY`: y is an integer with |y| >= 2^31, so x^y is never an
/// exact decimal128 -- no exact rules, and a D48 u that lands on an integer is
/// still Inexact (PowHugeIntegerExponentWorkOrder.md HY-3).
fn powFromD48(x: D128, y: D128, preferred: i64, rounding: Round, ctxnull: ?*Context, sign: bool, integerY: bool) D128 {
    const log10X48 = logd48.d48_logMagnitude(logd48.d48_fromD128(x, false), true);
    const u = d48mod.d48_multiply(logd48.d48_fromD128(y, d.d128_signFlag(y)), log10X48);
    if (integerY) {
        if (expd48.exp10Trivial(sign, u, rounding, ctxnull)) |t| {
            return decide.d48_forceInexact(t, ctxnull);
        }
        const s = expd48.exp10Scaled_d48(u);
        return expd48.finalizeScaled(sign, s.z, s.n, rounding, ctxnull);
    }
    // An integer u in range: x^y = 10^u exactly, at the preferred exponent
    // (pow(100, 0.5) = 10, not 1E+1). Non-integers read as minInt(i64).
    const l = d48round.d48_toLongOrMin(u);
    if ((l >= -6176) and (l <= 6144)) {
        return decide.d48_exactWithPreferred(sign, U128{ .v = 1 }, l, preferred, rounding, ctxnull);
    }
    if (expd48.exp10Trivial(sign, u, rounding, ctxnull)) |t| {
        return t;
    }
    const s = expd48.exp10Scaled_d48(u);
    const uMag = mulm.mulPow10_320(U320.fromDw0(1000), @max(0, d48mod.d48_sciExp(u) + 1));
    if (expd48.ambiguousScaled(s, u320m.add_320_320x320(expd48.E_EXP_D48, uMag))) {
        if (powExact(x, y, preferred, rounding, ctxnull)) |r| {
            return r;
        }
        if (!d48mod.d48_isZero(u) and (d48mod.d48_sciExp(u) < decide.TINY_SCI_EXP - 1)) {
            return decide.d48_forceInexact(decide.d48_onePlusTiny(!d48mod.d48_signFlag(u), rounding, ctxnull), ctxnull);
        }
    }
    return expd48.finalizeScaled(sign, s.z, s.n, rounding, ctxnull);
}

/// x^y when it is exactly a decimal128 value (D48ZigPrototypeWorkOrder.md Section 6.7),
/// for x > 0 and y not an integer; nil otherwise. Write y = m/n in lowest terms
/// (n = 2^a2*5^a5 >= 2) and x = 2^A*5^B*w with w coprime to 10. x^y is a finite
/// decimal iff n | A, n | B and w = r^n; then x^y = 2^(A*m/n)*5^(B*m/n)*r^m. For
/// w > 1, r >= 3 and r^m < 10^34 bound n and m by 71, and m must be positive (a
/// negative power of r doesn't terminate). Integer operations only; the result
/// takes the exponent closest to `preferred` (pow's preferred exponent).
fn powExact(x: D128, y: D128, preferred: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    // y = ±cy·10^−k with cy free of trailing zeros, then reduced to m/n.
    var cy: u128 = d.d128_u128(y).v;
    var qy: i64 = d.d128_qExp(y);
    while (cy % 10 == 0) {
        cy /= 10;
        qy += 1;
    }
    if (qy >= 0) {
        return null; // an integer y never reaches this path
    }
    const k = -qy;
    var t2: i64 = 0;
    while ((t2 < k) and ((cy & 1) == 0)) : (t2 += 1) {
        cy >>= 1;
    }
    var t5: i64 = 0;
    while ((t5 < k) and (cy % 5 == 0)) : (t5 += 1) {
        cy /= 5;
    }
    const m: u128 = cy;
    const a2 = k - t2;
    const a5 = k - t5;
    // |A|, |B| < 2^14: a larger n divides them only when x = 1 (decided elsewhere).
    if ((a2 > 20) or (a5 > 10)) {
        return null;
    }
    var n: i64 = @as(i64, 1) << @intCast(a2);
    var i: i64 = 0;
    while (i < a5) : (i += 1) {
        n *= 5;
    }

    // x = 2^A·5^B·w.
    var cx: u128 = d.d128_u128(x).v;
    const p2: i64 = @ctz(cx);
    cx >>= @intCast(p2);
    var p5: i64 = 0;
    while (cx % 5 == 0) : (p5 += 1) {
        cx /= 5;
    }
    const A = p2 + d.d128_qExp(x);
    const B = p5 + d.d128_qExp(x);
    if ((@rem(A, n) != 0) or (@rem(B, n) != 0)) {
        return null;
    }

    // r^m, with w = r^n checked one root at a time (each step must be exact).
    var rm: u128 = 1;
    if (cx != 1) {
        if ((n > 71) or d.d128_signFlag(y) or (m > 71)) {
            return null;
        }
        var r = cx;
        i = 0;
        while (i < a5) : (i += 1) {
            r = iroot5(r) orelse return null;
        }
        i = 0;
        while (i < a2) : (i += 1) {
            const sq: u128 = std.math.sqrt(r);
            if (sq * sq != r) {
                return null;
            }
            r = sq;
        }
        var j: u128 = 0;
        while (j < m) : (j += 1) {
            const t = @mulWithOverflow(rm, r);
            if ((t[1] != 0) or (t[0] >= POW10_34)) {
                return null;
            }
            rm = t[0];
        }
    }

    // x^y = 2^ap·5^bp·r^m = coeff·10^min(ap, bp).
    const mMag: i128 = @intCast(m); // m < 10^34 < 2^127
    const mS: i128 = if (d.d128_signFlag(y)) -mMag else mMag;
    const ap: i128 = @divExact(A, n) * mS;
    const bp: i128 = @divExact(B, n) * mS;
    const dd = ap - bp;
    if ((dd > 112) or (dd < -48)) {
        return null; // 2^dd or 5^−dd alone is over 34 digits
    }
    const e = @min(ap, bp);
    if ((e < -6176 - 40) or (e > 6144 + 40)) {
        return null; // fully out of range: the D48 path decides
    }
    var f: u128 = 1;
    if (dd >= 0) {
        f = @as(u128, 1) << @intCast(dd);
    } else {
        i = 0;
        while (i < -dd) : (i += 1) {
            f *= 5;
        }
    }
    const t = @mulWithOverflow(rm, f);
    if ((t[1] != 0) or (t[0] >= POW10_34)) {
        return null;
    }
    return decide.d48_exactWithPreferred(false, U128{ .v = t[0] }, @intCast(e), preferred, rounding, ctxnull);
}

const POW10_34: u128 = 10_000_000_000_000_000_000_000_000_000_000_000;

/// The exact integer fifth root of v, or nil: binary search over r < 7*10^6
/// (r^5 < 10^34), so no floating point and at most 23 steps.
fn iroot5(v: u128) ?u128 {
    if (v >= POW10_34) {
        return null; // r^5 < 10^34 keeps r below 7·10^6
    }
    var lo: u128 = 0;
    var hi: u128 = 7_000_000;
    while (lo < hi) {
        const mid = (lo + hi + 1) >> 1;
        if (mid * mid * mid * mid * mid <= v) {
            lo = mid;
        } else {
            hi = mid - 1;
        }
    }
    return if (lo * lo * lo * lo * lo == v) lo else null;
}

/// True iff x is an exact integer (a finite value with no fractional part).
pub fn d128_isExactIntegral(x: D128) bool {
    if (!d.d128_isFIN(x)) {
        return false;
    }
    if (d.d128_isZER(x)) {
        return true;
    }
    const q = d.d128_qExp(x);
    if (q >= 0) {
        return true;
    }
    const drop = -q;
    const digitLen = d.d128_digitLen(x);
    if (drop >= digitLen) {
        return false; // |x| < 1, nonzero
    }
    const qr = div_pow10.div_128_pow10_q128res(d.d128_u128(x), drop);
    return qr.residue == residue.RESIDUE_EXACT;
}

/// True iff x is an odd integer. The caller guarantees x is an exact integer.
fn d128_isOddIntegral(x: D128) bool {
    const q = d.d128_qExp(x);
    if (q > 0) {
        return false; // a multiple of 10
    }
    const c = d.d128_u128(x);
    if (q == 0) {
        return (c.dw0() & 1) != 0;
    }
    const qr = div_pow10.div_128_pow10_q128res(c, -q);
    return (qr.quotDw0 & 1) != 0;
}
// MARK: - Tests

const print = @import("d128_print.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");
const D128_POW_ONE = d.d128_fromInt64(1);

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}
inline fn imax(a: i64, b: i64) i64 {
    return if (a > b) a else b;
}
