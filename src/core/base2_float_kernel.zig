// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The base-2 float kernel: Base2Float384, then Base2Float768 (base2_float_arithmetic.zig), for the
//! results the fixed-point paths cannot decide. Slow, simple and right: ported from
//! decimal128-c (core/src/Base2FloatKernel.c, core/src/Base2FloatKernelBody.h and
//! core/include/Base2FloatKernel.h), which ported it from decimal128-c-libbid 648b420
//! (src/bid_wide.c, src/bid_wide_impl.h), which checks it against a 20,000-bit oracle: exp,
//! ln, the rounding test, the hyperbolic functions, its trig functions and its inverse trig
//! functions (angle), to which the half-revolution forms are added. C includes its body once
//! for each BN (6 and 12); here Base2FloatKernel(BN) is the same functions on
//! Base2FloatArithmetic(BN) (base2_float_arithmetic.zig).
//! Each operation is right to a few last bits; BASE2_FLOAT_SAFE_BIT_COUNT leaves 80 bits for all of them.
//!
//! In Zig: C's unsigned arithmetic wraps (+%, -%) wherever C's does, and the double-precision
//! seeds and estimates (floor, log, atan) are C's.

const dpw = @import("../primitive/div_pow10_word_reciprocal.zig"); // udiv128_pow10, udiv128by64_pow10
const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const Context = @import("context.zig").Context;
const Round = @import("round.zig").Round;
const finalize = @import("finalize.zig"); // finalize_128_ctxnull
const residue = @import("../primitive/residue.zig");
const U128 = @import("../primitive/u128.zig").U128;
const ft = @import("finalize_tte.zig"); // p10lo, add64
const fx = @import("fixed_point_exp_log.zig"); // pack_128_64x64, shr_u64Array, mul_u64Array, neg_u64Array
const mpe = @import("multi_precision_elementary.zig"); // powerOfTen128
const verify = @import("../verify.zig").verify;
const base2_float_tables = @import("base2_float_tables.zig");
const BASE2_FLOAT_LN2 = base2_float_tables.BASE2_FLOAT_LN2;
const BASE2_FLOAT_PI = base2_float_tables.BASE2_FLOAT_PI;
const BASE2_FLOAT_INV_PI = base2_float_tables.BASE2_FLOAT_INV_PI;
const BASE2_FLOAT_INV_PI_WORDS = base2_float_tables.BASE2_FLOAT_INV_PI_WORDS;
const Base2FloatArithmetic = @import("base2_float_arithmetic.zig").Base2FloatArithmetic;

pub const HyperbolicFunction = enum {
    HYPERBOLIC_FUNCTION_SINH,
    HYPERBOLIC_FUNCTION_COSH,
    HYPERBOLIC_FUNCTION_TANH,
    HYPERBOLIC_FUNCTION_ASINH,
    HYPERBOLIC_FUNCTION_ACOSH,
    HYPERBOLIC_FUNCTION_ATANH,
};

/// The half-revolution kernels: sin, cos, tan and cot of pi g, for g in (0, 1/4] after the exact
/// reduction of d128_trig_pi.zig.
pub const TrigPiFunction = enum {
    TRIG_PI_FUNCTION_SIN,
    TRIG_PI_FUNCTION_COS,
    TRIG_PI_FUNCTION_TAN,
    TRIG_PI_FUNCTION_COT,
};

pub const TrigFunction = enum { TRIG_FUNCTION_SIN, TRIG_FUNCTION_COS, TRIG_FUNCTION_TAN };

pub const ArcFunction = enum { ARC_FUNCTION_ATAN2, ARC_FUNCTION_ASIN, ARC_FUNCTION_ACOS };

fn Base2FloatKernel(comptime BN: usize) type {
    return struct {
        const Base2Float = Base2FloatArithmetic(BN);
        const BASE2_FLOAT_SAFE_BIT_COUNT: i64 = 64 * Base2Float.words - 80;

        /// |a| below 2^20
        fn exp(a: Base2Float) Base2Float {
            if (a.isZero() or (a.e < -64 * Base2Float.words)) return Base2Float.add(Base2Float.of(1), a);
            const k: i64 = @intFromFloat(@floor(Base2Float.toDouble(if (a.e < -900) Base2Float.of(0) else a) * 1.4426950408889634 + 0.5));
            const ak: u64 = @abs(k);
            var r = Base2Float.sub(a, Base2Float.scale(Base2Float.mulw(Base2Float.load(&BASE2_FLOAT_LN2, 0), ak), 0));
            if (k < 0) r = Base2Float.add(a, Base2Float.mulw(Base2Float.load(&BASE2_FLOAT_LN2, 0), ak));
            r.e -= 12;
            var s = Base2Float.of(1);
            var n: i64 = @divTrunc(64 * Base2Float.words, 12);
            while (n >= 1) : (n -= 1) s = Base2Float.add(Base2Float.of(1), Base2Float.divw(Base2Float.mul(s, r), @intCast(n)));
            for (0..12) |_| s = Base2Float.sqr(s);
            return Base2Float.scale(s, k);
        }

        /// a > 0
        fn ln(a_in: Base2Float) Base2Float {
            var a = a_in;
            var k = a.e;
            a.e = 0;
            if (Base2Float.toDouble(a) < 0.7) {
                a.e = 1;
                k -= 1;
            }
            const y = Base2Float.ofDouble(@log(Base2Float.toDouble(a)));
            const t = Base2Float.sub(Base2Float.mul(a, exp(Base2Float.negate(y))), Base2Float.of(1));
            var s = Base2Float.of(0);
            if (!t.isZero()) {
                var n: i64 = @divTrunc(64 * Base2Float.words, -t.e) + 2;
                while (n >= 1) : (n -= 1) s = Base2Float.sub(Base2Float.divw(Base2Float.of(1), @intCast(n)), Base2Float.mul(t, s));
                s = Base2Float.mul(s, t);
            }
            var l = Base2Float.mulw(Base2Float.load(&BASE2_FLOAT_LN2, 0), @abs(k));
            l.neg = k < 0;
            // Near 1, where they would cancel, k is 0.
            return Base2Float.add(l, Base2Float.add(y, s));
        }

        /// Rounds v, whose error is below 2^(v.e - safe). null when undecided; 12 words take
        /// the result as it is.
        fn round(v_in: Base2Float, safe: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
            var v = v_in;
            if (v.isZero() or ((safe < 130) and (BN != 12))) return null;
            const neg = v.neg;
            v.neg = false;
            var dg: i64 = @intFromFloat(@floor((@as(f64, @floatFromInt(v.e)) - 1) * 0.30102999566398120));
            for (0..4) |_| {
                const y = Base2Float.pow10(v, 33 - dg);
                if ((y.e < 100) or (y.e > 127)) return null; // y is near 10^33 to 10^34
                var o: [BN + 2]u64 = undefined;
                var a = [_]u64{0} ** (BN + 2);
                for (0..BN) |i| a[i] = y.w[i];
                // the value is a / 2^(64 BN - y.e): the integer, and the 256 bits below it
                fx.shr_u64Array(&o, 6, &a, BN, if (64 * Base2Float.words - y.e - 256 < 0) 0 else 64 * Base2Float.words - y.e - 256);
                const z = fx.pack_128_64x64(o[5], o[4]);
                if (!(z < mpe.powerOfTen128(34))) {
                    dg += 1;
                    continue;
                }
                if (z < mpe.powerOfTen128(33)) {
                    dg -= 1;
                    continue;
                }
                const f = [4]u64{ o[0] << 1, (o[1] << 1) | (o[0] >> 63), (o[2] << 1) | (o[1] >> 63), (o[3] << 1) | (o[2] >> 63) };
                var window = safe - y.e;
                if (window > 250) window = 250;
                const ones = ~@as(u64, 0);
                var all0: u64 = 0;
                var all1: u64 = ones;
                var left = window - 1;
                var i: isize = 3;
                while ((left > 0) and (i >= 0)) : ({
                    left -= 64;
                    i -= 1;
                }) {
                    const mask: u64 = if (left >= 64) ones else ~(ones >> @as(u6, @intCast(left)));
                    all0 |= (f[@intCast(i)] & mask);
                    all1 &= (f[@intCast(i)] | ~mask);
                }
                if (((window < 8) or (all0 == 0) or (all1 == ones)) and (BN != 12)) return null;
                const res = if ((o[3] >> 63) != 0) residue.RESIDUE_GT_HALF else residue.RESIDUE_LT_HALF;
                return finalize.finalize_128_ctxnull(neg, dg - 33, U128{ .v = z }, res, rounding, ctxnull);
            }
            return null;
        }

        /// |x| = c 10^q, below 10^5 for sinh and cosh.
        fn hyperbolic(fun: HyperbolicFunction, neg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
            const x = Base2Float.pow10(Base2Float.of128(c), q);
            const one = Base2Float.of(1);
            var v: Base2Float = undefined;
            var safe: i64 = BASE2_FLOAT_SAFE_BIT_COUNT;
            if ((fun == .HYPERBOLIC_FUNCTION_SINH) or (fun == .HYPERBOLIC_FUNCTION_COSH) or (fun == .HYPERBOLIC_FUNCTION_TANH)) {
                const e = exp(x);
                const i = Base2Float.inv(e);
                const sum = Base2Float.add(e, i);
                const diff = Base2Float.sub(e, i);
                if (fun != .HYPERBOLIC_FUNCTION_COSH) safe -= e.e - diff.e; // for a small x
                v = if (fun == .HYPERBOLIC_FUNCTION_TANH) Base2Float.div(diff, sum) else Base2Float.scale(if (fun == .HYPERBOLIC_FUNCTION_SINH) diff else sum, -1);
            } else {
                // |x - 1| exactly, for x near 1
                const unit: u128 = if ((q <= 0) and (q >= -34)) mpe.powerOfTen128(-q) else 0;
                var less = if (unit != 0)
                    Base2Float.pow10(Base2Float.of128(if (unit < c) c - unit else unit - c), q)
                else
                    Base2Float.sub(x, one);
                less.neg = false;
                if (fun == .HYPERBOLIC_FUNCTION_ATANH) {
                    v = Base2Float.scale(ln(Base2Float.div(Base2Float.add(one, x), less)), -1);
                } else {
                    const sq = if (fun == .HYPERBOLIC_FUNCTION_ACOSH) Base2Float.mul(less, Base2Float.add(x, one)) else Base2Float.add(Base2Float.sqr(x), one);
                    v = ln(Base2Float.add(x, Base2Float.sqrt(sq)));
                }
                if (v.e < 0) safe += v.e - 1; // the logarithm of a value near 1
            }
            v.neg = neg;
            return round(v, safe, rounding, ctxnull);
        }

        /// sin a, for 0 <= a <= pi/2
        fn sin(a: Base2Float) Base2Float {
            const q = Base2Float.sqr(a);
            var s = Base2Float.of(1);
            var n: i64 = 12 * Base2Float.words + 12;
            while (n >= 1) : (n -= 1) s = Base2Float.sub(Base2Float.of(1), Base2Float.divw(Base2Float.mul(q, s), @intCast(2 * n * (2 * n + 1))));
            return Base2Float.mul(a, s);
        }

        /// fn of pi g, g = n 10^-k / 2^a in (0, 1/4]: sin pi g, and cos pi g as sin pi (1/2 - g).
        fn trigPi(fun: TrigPiFunction, neg: bool, n: u128, k: i64, a: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
            const g = Base2Float.scale(Base2Float.pow10(Base2Float.of128(n), -k), -a);
            const pi = Base2Float.load(&BASE2_FLOAT_PI, 2);
            const sn = sin(Base2Float.mul(pi, g));
            var v = sn;
            if (fun != .TRIG_PI_FUNCTION_SIN) {
                const cs = sin(Base2Float.mul(pi, Base2Float.sub(Base2Float.scale(Base2Float.of(1), -1), g)));
                v = if (fun == .TRIG_PI_FUNCTION_COS) cs else if (fun == .TRIG_PI_FUNCTION_TAN) Base2Float.div(sn, cs) else Base2Float.div(cs, sn);
            }
            v.neg = neg;
            return round(v, BASE2_FLOAT_SAFE_BIT_COUNT, rounding, ctxnull);
        }

        const Turns = struct { d: Base2Float, odd: bool, above: bool, toHalf: Base2Float };

        /// x / pi, plus 1/2 if asked, is k + f. Returns f's distance to the nearest integer,
        /// whether k is odd, whether f is above 1/2, and 1/2 less that distance. |x| = c 10^q at
        /// least 10^-21. The 7 words beyond BN cover 126 bits that a distance can lose, 70 for a
        /// small x, and c's 113.
        fn turns(c: u128, q_in: i64, plusHalf: bool) Turns {
            var q = q_in;
            var w: [BASE2_FLOAT_INV_PI_WORDS + 2]u64 = undefined;
            const cw = [2]u64{ fx.low64(c), fx.high64(c) };
            const n: usize = @intCast(Base2Float.words + 7 + (if (q > 0) @divTrunc(q * 10, 192) + 1 else 0)); // log2(10) / 64 is below 10 / 192
            fx.mul_u64Array(&w, @as([*]const u64, &BASE2_FLOAT_INV_PI) + (BASE2_FLOAT_INV_PI_WORDS - n), n, &cw, 2);
            while (q < 0) : (q += 19) {
                const t = if (q > -19) -q else 19;
                var r: u64 = 0;
                var i: usize = n + 2;
                while (i > 0) {
                    i -= 1;
                    const qr = dpw.udiv128_pow10(r, w[i], t);
                    w[i] = qr.q;
                    r = qr.r;
                }
                if (q > -19) break;
            }
            while (q > 0) : (q -= 19) { // only the lowest word of the integer is kept
                const t = ft.p10lo(if (q < 19) q else 19);
                var carry: u64 = 0;
                for (0..n + 1) |i| {
                    const v = @as(u128, w[i]) * t + carry;
                    w[i] = fx.low64(v);
                    carry = fx.high64(v);
                }
            }
            if (plusHalf) {
                const s = ft.add64(w[n - 1], @as(u64, 1) << 63, 0);
                w[n - 1] = s.v;
                w[n] +%= s.c;
            }
            const odd = (w[n] & 1) != 0;
            const above = (w[n - 1] >> 63) != 0;
            if (above) fx.neg_u64Array(&w, n);
            const dist = Base2Float.norm(&w, n, 0, false);
            fx.neg_u64Array(&w, n);
            w[n - 1] ^= @as(u64, 1) << 63;
            return .{ .d = dist, .odd = odd, .above = above, .toHalf = Base2Float.norm(&w, n, 0, false) };
        }

        /// sin, cos or tan of x = (-1)^xneg c 10^q: decimal128-c-libbid's trig.
        fn trig(fun: TrigFunction, xneg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
            const pi = Base2Float.load(&BASE2_FLOAT_PI, 2);
            const tr = turns(c, q, fun == .TRIG_FUNCTION_COS);
            var v = sin(Base2Float.mul(pi, tr.d));
            if (fun == .TRIG_FUNCTION_TAN) v = Base2Float.div(v, sin(Base2Float.mul(pi, tr.toHalf)));
            v.neg = if (fun == .TRIG_FUNCTION_SIN) (xneg != tr.odd) else if (fun == .TRIG_FUNCTION_COS) tr.odd else (xneg != tr.above);
            return round(v, BASE2_FLOAT_SAFE_BIT_COUNT, rounding, ctxnull);
        }

        /// atan t, for 0 <= t <= 1: y + atan((t cos y - sin y) / (cos y + t sin y)), y = atan t in
        /// double. A t below 2^-64 BN is its own arctangent to more than BN words
        /// (atan t = t - t^3/3 + ...).
        fn atan(t_in: Base2Float) Base2Float {
            var t = t_in;
            if (t.isZero() or (t.e < -64 * Base2Float.words)) return t;
            const y = Base2Float.ofDouble(std.math.atan(Base2Float.toDouble(t)));
            if (!y.isZero()) {
                const sn = sin(y);
                const cs = sin(Base2Float.sub(Base2Float.load(&BASE2_FLOAT_PI, 1), y));
                t = Base2Float.div(Base2Float.sub(Base2Float.mul(t, cs), sn), Base2Float.add(cs, Base2Float.mul(t, sn)));
            }
            if (t.isZero()) return y;
            const q = Base2Float.sqr(t); // t is below 2^-45
            var s = Base2Float.of(0);
            var n: i64 = @divTrunc(64 * Base2Float.words, -2 * t.e) + 2;
            while (n >= 0) : (n -= 1) s = Base2Float.sub(Base2Float.divw(Base2Float.of(1), @intCast(2 * n + 1)), Base2Float.mul(q, s));
            return Base2Float.add(y, Base2Float.mul(t, s));
        }

        /// The angle of the point (xc 10^xq, yc 10^yq), or of (-xc 10^xq, yc 10^yq) if left, in
        /// radians, or divided by pi if pi. Not both are 0. For asin and acos, where one of them is
        /// at most 1 (the other's c and q are not used), the other is the root of 1 less its
        /// square, which is exact for an argument near 1.
        fn angle(fun: ArcFunction, pi: bool, neg: bool, left: bool, yc: u128, yq: i64, xc: u128, xq: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
            var y = Base2Float.pow10(Base2Float.of128(yc), yq);
            var x = Base2Float.pow10(Base2Float.of128(xc), xq);
            const one = Base2Float.of(1);
            if (fun != .ARC_FUNCTION_ATAN2) {
                const a = if (fun == .ARC_FUNCTION_ASIN) y else x;
                const c = if (fun == .ARC_FUNCTION_ASIN) yc else xc;
                const q = if (fun == .ARC_FUNCTION_ASIN) yq else xq;
                var less = Base2Float.sub(one, a);
                if ((q <= 0) and (q >= -34)) less = Base2Float.pow10(Base2Float.of128(mpe.powerOfTen128(-q) -% c), q); // exact, near 1
                const root = Base2Float.sqrt(Base2Float.mul(less, Base2Float.add(one, a)));
                if (fun == .ARC_FUNCTION_ASIN) {
                    x = root;
                } else {
                    y = root;
                }
            }
            const dd = Base2Float.sub(x, y);
            const half = Base2Float.load(&BASE2_FLOAT_PI, 1);
            var v = if (dd.neg) Base2Float.sub(half, atan(Base2Float.div(x, y))) else atan(Base2Float.div(y, x));
            if (left) v = Base2Float.sub(Base2Float.load(&BASE2_FLOAT_PI, 2), v);
            if (pi) v = Base2Float.div(v, Base2Float.load(&BASE2_FLOAT_PI, 2));
            v.neg = neg;
            return round(v, BASE2_FLOAT_SAFE_BIT_COUNT, rounding, ctxnull);
        }
    };
}

/// fn of x = (-1)^neg c 10^q, correctly rounded, with every flag. |x| below 10^5 for sinh and
/// cosh; not 0, and inside the domain (acosh: x > 1; atanh: |x| < 1); not an exact result.
pub fn base2FloatHyperbolic(fun: HyperbolicFunction, neg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (Base2FloatKernel(6).hyperbolic(fun, neg, c, q, rounding, ctxnull)) |r| return r;
    if (Base2FloatKernel(12).hyperbolic(fun, neg, c, q, rounding, ctxnull)) |r| return r;
    verify(false, "12 words round every result");
    return d.D128_QNAN0;
}

/// fn of pi g, g = n 10^-k / 2^a (n nonzero, k at least 1, a 0 or 1) in (0, 1/4], with the sign
/// neg, correctly rounded, with every flag. Never an exact result (d128_trig_pi.zig takes those),
/// and for cos, g at least 10^-18 (d128_trig_pi.zig nudges 1 below that).
pub fn base2FloatTrigPi(fun: TrigPiFunction, neg: bool, n: u128, k: i64, a: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (Base2FloatKernel(6).trigPi(fun, neg, n, k, a, rounding, ctxnull)) |r| return r;
    if (Base2FloatKernel(12).trigPi(fun, neg, n, k, a, rounding, ctxnull)) |r| return r;
    verify(false, "12 words round every result");
    return d.D128_QNAN0;
}

/// sin, cos or tan of x = (-1)^xneg c 10^q, c nonzero and |x| at least 10^-21, correctly
/// rounded, with every flag.
pub fn base2FloatTrig(fun: TrigFunction, xneg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (Base2FloatKernel(6).trig(fun, xneg, c, q, rounding, ctxnull)) |r| return r;
    if (Base2FloatKernel(12).trig(fun, xneg, c, q, rounding, ctxnull)) |r| return r;
    verify(false, "12 words round every result");
    return d.D128_QNAN0;
}

/// The angle of the point (x, y), x = (-1)^left xc 10^xq and y = yc 10^yq, in radians, or in
/// half-revolutions if pi, with the sign neg, correctly rounded, with every flag: atan2 (atan is
/// atan2(y, 1)); for asin, y = c 10^q is the argument and x the root of 1 - y^2; for acos, x is
/// |argument| and y the root of 1 - x^2. Not both of x and y are 0; asin and acos of an argument
/// below 1 in magnitude; never an exact result.
pub fn base2FloatAngle(fun: ArcFunction, pi: bool, neg: bool, left: bool, yc: u128, yq: i64, xc: u128, xq: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (Base2FloatKernel(6).angle(fun, pi, neg, left, yc, yq, xc, xq, rounding, ctxnull)) |r| return r;
    if (Base2FloatKernel(12).angle(fun, pi, neg, left, yc, yq, xc, xq, rounding, ctxnull)) |r| return r;
    verify(false, "12 words round every result");
    return d.D128_QNAN0;
}
