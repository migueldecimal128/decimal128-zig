//! pow(x, y) = exp10(y·log10(x)), full 38-digit precision through the product so
//! the result is rounded exactly once. Integer exponents route to pown; the
//! special classes and the GDAS preferred exponent match the Swift reference.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const d38mod = @import("d38.zig");
const D38 = d38mod.D38;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const compare = @import("d128_arith_compare.zig");
const exp = @import("d128_exp.zig");
const log = @import("d128_log.zig");
const pown = @import("d128_pown.zig");
const strip = @import("d128_strip_trailing_zeros.zig");
const toint = @import("d128_to_integral.zig");
const d38round = @import("d38_round_to_integral.zig");
const div_pow10 = @import("div_pow10.zig");
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const wide_d48 = @import("build_options").wide_d48;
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

fn d128_isExactIntegral(x: D128) bool {
    if (!d.d128_isFIN(x)) return false;
    if (d.d128_isZER(x)) return true;
    const q = d.d128_qExp(x);
    if (q >= 0) return true;
    const drop = -q;
    const digitLen = d.d128_digitLen(x);
    if (drop >= digitLen) return false; // |x| < 1, nonzero
    const qr = div_pow10.div_128_pow10_q128res(d.d128_u128(x), drop);
    return qr.residue == residue.RESIDUE_EXACT;
}

fn d128_isOddIntegral(x: D128) bool {
    const q = d.d128_qExp(x);
    if (q > 0) return false; // a multiple of 10
    const c = d.d128_u128(x);
    if (q == 0) return (c.dw0() & 1) != 0;
    const qr = div_pow10.div_128_pow10_q128res(c, -q);
    return (qr.quotDw0 & 1) != 0;
}

fn powZerFnz(y: D128, ctxnull: ?*Context) D128 {
    if (d.d128_signFlag(y)) return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, false); // y<0 → +inf
    return d.d128_zero(false, 0); // y>0 → +0
}

fn powInfFnz(y: D128) D128 {
    if (d.d128_signFlag(y)) return d.d128_zero(false, 0); // y<0 → +0
    return d.D128_POS_INFINITY; // y>0 → +inf
}

fn powFnzInf(x: D128, y: D128) D128 {
    if (d.d128_isFNZ(x) and (compare.cmpMagFnzFnz(x, d.d128_fromInt64(1)) == 0)) return d.d128_fromInt64(1);
    const xLessThanOne = d.d128_isFNZ(x) and (d.d128_sciExp(x) < 0);
    const yNeg = d.d128_signFlag(y);
    return if (xLessThanOne != yNeg) d.d128_zero(false, 0) else d.D128_POS_INFINITY;
}

fn applyPreferredScale(x: D128, preferredQExp: i64) D128 {
    const xQ = d.d128_qExp(x);
    const qDelta = xQ - preferredQExp;
    if (qDelta == 0) return x;
    if (qDelta > 0) {
        var headroom = 34 - d.d128_digitLen(x);
        const hr2 = xQ - Q_TINY;
        if (hr2 < headroom) headroom = hr2;
        if (qDelta <= headroom) {
            const c = d.d128_u128(x);
            const scaled = mulPow10_128_128(c.dw0(), c.dw1(), qDelta);
            return d.decimalFNZ_64x64(d.d128_signFlag(x), xQ - qDelta, scaled.dw0(), scaled.dw1());
        }
        return x;
    }
    return strip.d128_stripTrailingZeros(x, -qDelta);
}

fn powPreferredQExp(x: D128, y: D128, yd: D38) i64 {
    const qX = d.d128_qExp(x);
    if (qX == 0) return 0;
    if (d.d128_sciExp(y) >= 5) return if (d.d128_signFlag(y)) Q_TINY else Q_MAX;
    const prod = d38mod.d38_multiply(yd, d38mod.d38_fromInt32(qX));
    const floored = d38round.d38_roundToIntegralTowardNegative(prod);
    var l = d38round.d38_toLongOrMin(floored);
    if (l > Q_MAX) l = Q_MAX;
    if (l < Q_TINY) l = Q_TINY;
    return l;
}

/// x^y when it is exactly a decimal128 value (D48ZigPrototypeWorkOrder.md §6.7),
/// for x > 0 and y not an integer; null otherwise. Write y = m/n in lowest terms
/// (n = 2^a2·5^a5 >= 2) and x = 2^A·5^B·w with w coprime to 10. x^y is a finite
/// decimal iff n | A, n | B and w = r^n; then x^y = 2^(A·m/n)·5^(B·m/n)·r^m. For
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
    if (qy >= 0) return null; // an integer y never reaches this path
    const k = -qy;
    var t2: i64 = 0;
    while ((t2 < k) and ((cy & 1) == 0)) : (t2 += 1) cy >>= 1;
    var t5: i64 = 0;
    while ((t5 < k) and (cy % 5 == 0)) : (t5 += 1) cy /= 5;
    const m: u128 = cy;
    const a2 = k - t2;
    const a5 = k - t5;
    // |A|, |B| < 2^14: a larger n divides them only when x = 1 (decided elsewhere).
    if ((a2 > 20) or (a5 > 10)) return null;
    const n: i64 = (@as(i64, 1) << @intCast(a2)) * std.math.pow(i64, 5, a5);

    // x = 2^A·5^B·w.
    var cx: u128 = d.d128_u128(x).v;
    const p2: i64 = @ctz(cx);
    cx >>= @intCast(p2);
    var p5: i64 = 0;
    while (cx % 5 == 0) : (p5 += 1) cx /= 5;
    const A = p2 + d.d128_qExp(x);
    const B = p5 + d.d128_qExp(x);
    if ((@rem(A, n) != 0) or (@rem(B, n) != 0)) return null;

    // r^m, with w = r^n checked one root at a time (each step must be exact).
    var rm: u128 = 1;
    if (cx != 1) {
        if ((n > 71) or d.d128_signFlag(y) or (m > 71)) return null;
        var r = cx;
        var j: i64 = 0;
        while (j < a5) : (j += 1) r = iroot5(r) orelse return null;
        j = 0;
        while (j < a2) : (j += 1) {
            const sq: u128 = std.math.sqrt(r);
            if (sq * sq != r) return null;
            r = sq;
        }
        var i: u128 = 0;
        while (i < m) : (i += 1) {
            const t = @mulWithOverflow(rm, r);
            if ((t[1] != 0) or (t[0] >= POW10_34)) return null;
            rm = t[0];
        }
    }

    // x^y = 2^ap·5^bp·r^m = coeff·10^min(ap, bp).
    const mMag: i128 = @intCast(m); // m < 10^34 < 2^127
    const mS: i128 = if (d.d128_signFlag(y)) -mMag else mMag;
    const ap: i128 = @divExact(A, n) * mS;
    const bp: i128 = @divExact(B, n) * mS;
    const dd = ap - bp;
    if ((dd > 112) or (dd < -48)) return null; // 2^dd or 5^−dd alone is over 34 digits
    const e = @min(ap, bp);
    if ((e < -6176 - 40) or (e > 6144 + 40)) return null; // fully out of range: the D48 path decides
    const f: u128 = if (dd >= 0) @as(u128, 1) << @intCast(dd) else std.math.pow(u128, 5, @intCast(-dd));
    const t = @mulWithOverflow(rm, f);
    if ((t[1] != 0) or (t[0] >= POW10_34)) return null;
    return decide.d48_exactWithPreferred(false, U128{ .v = t[0] }, @intCast(e), preferred, rounding, ctxnull);
}

const POW10_34: u128 = 10_000_000_000_000_000_000_000_000_000_000_000;

/// The exact integer fifth root of v, or null.
fn iroot5(v: u128) ?u128 {
    if (v >= POW10_34) return null; // r^5 < 10^34 keeps r below 7·10^6
    const est: u128 = @intFromFloat(@round(std.math.pow(f64, @floatFromInt(v), 0.2)));
    var r: u128 = if (est > 0) est - 1 else 0;
    while (r <= est + 1) : (r += 1) {
        if (r * r * r * r * r == v) return r;
    }
    return null;
}

/// pow(x, y) = 10^u, u = y·log10(x), over D48, rounded once. The D48
/// bound grows with |u|: log10(x)'s relative error ~E_LOG_D48 units becomes an
/// absolute error |u|·1e−44 in u, a relative error ≈ 2.3·|u|·1e−44 of 10^u:
/// < 1000·|u| units. An ambiguous result goes to the exact rules (powExact, then
/// the tiny-argument rule); one they don't decide is rounded as is (the
/// documented gap, CrossPlatformArchitecture.md §12).
fn powFromD48(x: D128, y: D128, preferred: i64, rounding: Round, ctxnull: ?*Context) D128 {
    const log10X48 = logd48.d48_logMagnitude(logd48.d48_fromD128(x, false), true);
    const u = d48mod.d48_multiply(logd48.d48_fromD128(y, d.d128_signFlag(y)), log10X48);
    if (expd48.exp10Trivial(u, rounding, ctxnull)) |t| return t;
    const s = expd48.exp10Scaled_d48(u);
    const uMag = mulm.mulPow10_320(U320.fromDw0(1000), @max(0, d48mod.d48_sciExp(u) + 1));
    if (expd48.ambiguousScaled(s, u320m.add_320_320x320(expd48.E_EXP_D48, uMag))) {
        if (powExact(x, y, preferred, rounding, ctxnull)) |r| return r;
        if (!d48mod.d48_isZero(u) and (d48mod.d48_sciExp(u) < decide.TINY_SCI_EXP - 1)) {
            return decide.d48_forceInexact(decide.d48_onePlusTiny(!d48mod.d48_signFlag(u), rounding, ctxnull), ctxnull);
        }
    }
    return expd48.finalizeScaled(s.z, s.n, rounding, ctxnull);
}

fn powFnzFnz(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .POWER_OF_NEG_BASE_NON_INTEGER_EXPONENT);
    }
    const xd = d38mod.d38_fromSignQExp_64x64(false, d.d128_qExp(x), x.ubdLo64, d.d128_hi49(x));
    const yd = d38mod.d38_fromSignQExp_64x64(d.d128_signFlag(y), d.d128_qExp(y), y.ubdLo64, d.d128_hi49(y));

    // The preferred exponent (powPreferredQExp) stays on D38: y·Q(x) is exact there.
    if (comptime wide_d48) {
        const preferred = powPreferredQExp(x, y, yd);
        const result = powFromD48(x, y, preferred, rounding, ctxnull);
        return if (d.d128_isFNZ(result)) applyPreferredScale(result, preferred) else result;
    }
    const log10X = log.d38_logMagnitude(xd, true);
    const yLog10X = d38mod.d38_multiply(yd, log10X);
    const result = exp.d128_exp10_from_d38(yLog10X, rounding, ctxnull);

    if (d.d128_isFNZ(result)) {
        return applyPreferredScale(result, powPreferredQExp(x, y, yd));
    }
    return result;
}

pub fn d128_pow_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (d128_isExactIntegral(y)) {
        const n = toint.d128_toInt64TowardZero_ctxnull(y, null);
        if ((n > INT32_MIN) and (n <= INT32_MAX)) {
            return pown.d128_pown_rnd_ctxnull(x, n, rounding, ctxnull);
        }
        if (d.d128_isFNZ(x) and (compare.cmpMagFnzFnz(x, d.d128_fromInt64(1)) == 0)) {
            const neg = d.d128_signFlag(x) and d128_isOddIntegral(y);
            return if (neg) d.d128_fromInt64(-1) else d.d128_fromInt64(1);
        }
    }

    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        // pow(1, qNaN) = 1 with no exception (IEEE 754-2019 §9.2).
        if (d.d128_isFNZ(x) and !d.d128_signFlag(x) and d.d128_isQNAN(y) and (compare.cmpMagFnzFnz(x, d.d128_fromInt64(1)) == 0)) {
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
        if (d.d128_isINF(y)) return powFnzInf(x, y);
        return powInfFnz(y);
    }
    if (d.d128_isINF(y)) {
        return powFnzInf(x, y);
    }
    return powFnzFnz(x, y, rounding, ctxnull);
}

pub fn d128_pow_tte(x: D128, y: D128) D128 {
    return d128_pow_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_pow_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_pow_rnd_ctxnull(x, y, rnd, null);
}
pub fn d128_pow_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_pow_rnd_ctxnull(x, y, ctx.round, ctx);
}

// MARK: - Tests

const print = @import("d128_print.zig");
const expect = std.testing.expect;

fn approx(x: D128, comptime lit: []const u8) bool {
    var buf: [64]u8 = undefined;
    const n = print.d128_format(x, print.FORMAT_AUTO, &buf);
    return std.mem.startsWith(u8, buf[0..@intCast(n)], lit);
}

test "pow with integer exponents routes to pown" {
    // 2^10 = 1024, 3^-2 = 0.111...
    try expect(d.d128_u128(d128_pow_tte(d.decimalFNZ_64x64(false, 0, 2, 0), d.decimalFNZ_64x64(false, 0, 10, 0))).v == 1024);
    // 9^0.5 = 3.
    try expect(approx(d128_pow_tte(d.decimalFNZ_64x64(false, 0, 9, 0), d.decimalFNZ_64x64(false, -1, 5, 0)), "3"));
}

test "pow with fractional exponents" {
    // 2^0.5 = sqrt(2) ≈ 1.41421356237309504880168872420...
    try expect(approx(d128_pow_tte(d.decimalFNZ_64x64(false, 0, 2, 0), d.decimalFNZ_64x64(false, -1, 5, 0)), "1.4142135623730950488016887242"));
    // pow(1, NaN) = 1 (no exception).
    try expect(d.d128_u128(d128_pow_tte(d.decimalFNZ_64x64(false, 0, 1, 0), d.D128_QNAN0)).v == 1);
    // pow(negative, non-integer) → NaN + invalid.
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    try expect(d.d128_isQNAN(d128_pow_ctx(d.decimalFNZ_64x64(true, 0, 2, 0), d.decimalFNZ_64x64(false, -1, 5, 0), &ctx)) and ctx.isSet(.INVALID_OPERATION));
}
