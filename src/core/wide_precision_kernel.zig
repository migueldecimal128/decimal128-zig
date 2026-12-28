// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The wide-precision kernel: binary floating point of 6, then 12, 64-bit words, for the
//! results the fixed-point paths cannot decide. Slow, simple and right: ported from
//! decimal128-c (core/src/WidePrecisionKernel.c, core/src/WidePrecisionKernelBody.h and
//! core/include/WidePrecisionKernel.h), which ported it from decimal128-c-libbid 648b420
//! (src/bid_wide.c, src/bid_wide_impl.h), which checks it against a 20,000-bit oracle: exp,
//! ln, the rounding test, the hyperbolic functions, its trig functions and its inverse trig
//! functions (angle), to which the half-revolution forms are added. C includes its body once
//! for each BN (6 and 12); here WideKernel(BN) is the same functions on
//! WidePrecisionArithmetic(BN) (wide_precision_arithmetic.zig).
//! Each operation is right to a few last bits; WIDE_SAFE leaves 80 bits for all of them.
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
const fx = @import("fixed_point_exp_log.zig"); // fixedTen, wordsToUnsigned128, wordsShiftRight, wordsMultiply, wordsNegate
const verify = @import("../verify.zig").verify;
const wpt = @import("wide_precision_tables.zig");
const WIDE_LN2 = wpt.WIDE_LN2;
const WIDE_PI = wpt.WIDE_PI;
const WIDE_INV_PI = wpt.WIDE_INV_PI;
const WIDE_INV_PI_WORDS = wpt.WIDE_INV_PI_WORDS;
const WidePrecisionArithmetic = @import("wide_precision_arithmetic.zig").WidePrecisionArithmetic;

pub const WideHyperbolic = enum { SINH, COSH, TANH, ASINH, ACOSH, ATANH };

/// The half-revolution kernels: sin, cos, tan and cot of pi g, for g in (0, 1/4] after the exact
/// reduction of d128_trig_pi.zig.
pub const WideTrigPi = enum { SIN_PI, COS_PI, TAN_PI, COT_PI };

pub const WideTrig = enum { SIN, COS, TAN };

pub const WideArc = enum { ATAN2, ASIN, ACOS };

fn WideKernel(comptime BN: usize) type {
    return struct {
        const Wf = WidePrecisionArithmetic(BN);
        const WIDE_SAFE: i64 = 64 * Wf.words - 80;

        /// |a| below 2^20
        fn exp(a: Wf) Wf {
            if (a.isZero() or (a.e < -64 * Wf.words)) return Wf.add(Wf.of(1), a);
            const k: i64 = @intFromFloat(@floor(Wf.toDouble(if (a.e < -900) Wf.of(0) else a) * 1.4426950408889634 + 0.5));
            const ak: u64 = @abs(k);
            var r = Wf.sub(a, Wf.scale(Wf.mulw(Wf.load(&WIDE_LN2, 0), ak), 0));
            if (k < 0) r = Wf.add(a, Wf.mulw(Wf.load(&WIDE_LN2, 0), ak));
            r.e -= 12;
            var s = Wf.of(1);
            var n: i64 = @divTrunc(64 * Wf.words, 12);
            while (n >= 1) : (n -= 1) s = Wf.add(Wf.of(1), Wf.divw(Wf.mul(s, r), @intCast(n)));
            for (0..12) |_| s = Wf.sqr(s);
            return Wf.scale(s, k);
        }

        /// a > 0
        fn ln(a_in: Wf) Wf {
            var a = a_in;
            var k = a.e;
            a.e = 0;
            if (Wf.toDouble(a) < 0.7) {
                a.e = 1;
                k -= 1;
            }
            const y = Wf.ofDouble(@log(Wf.toDouble(a)));
            const t = Wf.sub(Wf.mul(a, exp(Wf.negate(y))), Wf.of(1));
            var s = Wf.of(0);
            if (!t.isZero()) {
                var n: i64 = @divTrunc(64 * Wf.words, -t.e) + 2;
                while (n >= 1) : (n -= 1) s = Wf.sub(Wf.divw(Wf.of(1), @intCast(n)), Wf.mul(t, s));
                s = Wf.mul(s, t);
            }
            var l = Wf.mulw(Wf.load(&WIDE_LN2, 0), @abs(k));
            l.neg = k < 0;
            // Near 1, where they would cancel, k is 0.
            return Wf.add(l, Wf.add(y, s));
        }

        /// Rounds v, whose error is below 2^(v.e - safe). null when undecided; 12 words take
        /// the result as it is.
        fn round(v_in: Wf, safe: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
            var v = v_in;
            if (v.isZero() or ((safe < 130) and (BN != 12))) return null;
            const neg = v.neg;
            v.neg = false;
            var dg: i64 = @intFromFloat(@floor((@as(f64, @floatFromInt(v.e)) - 1) * 0.30102999566398120));
            for (0..4) |_| {
                const y = Wf.pow10(v, 33 - dg);
                if ((y.e < 100) or (y.e > 127)) return null; // y is near 10^33 to 10^34
                var o: [BN + 2]u64 = undefined;
                var a = [_]u64{0} ** (BN + 2);
                for (0..BN) |i| a[i] = y.w[i];
                // the value is a / 2^(64 BN - y.e): the integer, and the 256 bits below it
                fx.wordsShiftRight(&o, 6, &a, BN, if (64 * Wf.words - y.e - 256 < 0) 0 else 64 * Wf.words - y.e - 256);
                const z = fx.wordsToUnsigned128(o[5], o[4]);
                if (!(z < fx.fixedTen(34))) {
                    dg += 1;
                    continue;
                }
                if (z < fx.fixedTen(33)) {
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
        fn hyperbolic(fun: WideHyperbolic, neg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
            const x = Wf.pow10(Wf.of128(c), q);
            const one = Wf.of(1);
            var v: Wf = undefined;
            var safe: i64 = WIDE_SAFE;
            if ((fun == .SINH) or (fun == .COSH) or (fun == .TANH)) {
                const e = exp(x);
                const i = Wf.inv(e);
                const sum = Wf.add(e, i);
                const diff = Wf.sub(e, i);
                if (fun != .COSH) safe -= e.e - diff.e; // for a small x
                v = if (fun == .TANH) Wf.div(diff, sum) else Wf.scale(if (fun == .SINH) diff else sum, -1);
            } else {
                // |x - 1| exactly, for x near 1
                const unit: u128 = if ((q <= 0) and (q >= -34)) fx.fixedTen(-q) else 0;
                var less = if (unit != 0)
                    Wf.pow10(Wf.of128(if (unit < c) c - unit else unit - c), q)
                else
                    Wf.sub(x, one);
                less.neg = false;
                if (fun == .ATANH) {
                    v = Wf.scale(ln(Wf.div(Wf.add(one, x), less)), -1);
                } else {
                    const sq = if (fun == .ACOSH) Wf.mul(less, Wf.add(x, one)) else Wf.add(Wf.sqr(x), one);
                    v = ln(Wf.add(x, Wf.sqrt(sq)));
                }
                if (v.e < 0) safe += v.e - 1; // the logarithm of a value near 1
            }
            v.neg = neg;
            return round(v, safe, rounding, ctxnull);
        }

        /// sin a, for 0 <= a <= pi/2
        fn sin(a: Wf) Wf {
            const q = Wf.sqr(a);
            var s = Wf.of(1);
            var n: i64 = 12 * Wf.words + 12;
            while (n >= 1) : (n -= 1) s = Wf.sub(Wf.of(1), Wf.divw(Wf.mul(q, s), @intCast(2 * n * (2 * n + 1))));
            return Wf.mul(a, s);
        }

        /// fn of pi g, g = n 10^-k / 2^a in (0, 1/4]: sin pi g, and cos pi g as sin pi (1/2 - g).
        fn trigPi(fun: WideTrigPi, neg: bool, n: u128, k: i64, a: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
            const g = Wf.scale(Wf.pow10(Wf.of128(n), -k), -a);
            const pi = Wf.load(&WIDE_PI, 2);
            const sn = sin(Wf.mul(pi, g));
            var v = sn;
            if (fun != .SIN_PI) {
                const cs = sin(Wf.mul(pi, Wf.sub(Wf.scale(Wf.of(1), -1), g)));
                v = if (fun == .COS_PI) cs else if (fun == .TAN_PI) Wf.div(sn, cs) else Wf.div(cs, sn);
            }
            v.neg = neg;
            return round(v, WIDE_SAFE, rounding, ctxnull);
        }

        const Turns = struct { d: Wf, odd: bool, above: bool, toHalf: Wf };

        /// x / pi, plus 1/2 if asked, is k + f. Returns f's distance to the nearest integer,
        /// whether k is odd, whether f is above 1/2, and 1/2 less that distance. |x| = c 10^q at
        /// least 10^-21. The 7 words beyond BN cover 126 bits that a distance can lose, 70 for a
        /// small x, and c's 113.
        fn turns(c: u128, q_in: i64, plusHalf: bool) Turns {
            var q = q_in;
            var w: [WIDE_INV_PI_WORDS + 2]u64 = undefined;
            const cw = [2]u64{ fx.low64(c), fx.high64(c) };
            const n: usize = @intCast(Wf.words + 7 + (if (q > 0) @divTrunc(q * 10, 192) + 1 else 0)); // log2(10) / 64 is below 10 / 192
            fx.wordsMultiply(&w, @as([*]const u64, &WIDE_INV_PI) + (WIDE_INV_PI_WORDS - n), n, &cw, 2);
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
            if (above) fx.wordsNegate(&w, n);
            const dist = Wf.norm(&w, n, 0, false);
            fx.wordsNegate(&w, n);
            w[n - 1] ^= @as(u64, 1) << 63;
            return .{ .d = dist, .odd = odd, .above = above, .toHalf = Wf.norm(&w, n, 0, false) };
        }

        /// sin, cos or tan of x = (-1)^xneg c 10^q: decimal128-c-libbid's trig.
        fn trig(fun: WideTrig, xneg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
            const pi = Wf.load(&WIDE_PI, 2);
            const tr = turns(c, q, fun == .COS);
            var v = sin(Wf.mul(pi, tr.d));
            if (fun == .TAN) v = Wf.div(v, sin(Wf.mul(pi, tr.toHalf)));
            v.neg = if (fun == .SIN) (xneg != tr.odd) else if (fun == .COS) tr.odd else (xneg != tr.above);
            return round(v, WIDE_SAFE, rounding, ctxnull);
        }

        /// atan t, for 0 <= t <= 1: y + atan((t cos y - sin y) / (cos y + t sin y)), y = atan t in
        /// double. A t below 2^-64 BN is its own arctangent to more than BN words
        /// (atan t = t - t^3/3 + ...).
        fn atan(t_in: Wf) Wf {
            var t = t_in;
            if (t.isZero() or (t.e < -64 * Wf.words)) return t;
            const y = Wf.ofDouble(std.math.atan(Wf.toDouble(t)));
            if (!y.isZero()) {
                const sn = sin(y);
                const cs = sin(Wf.sub(Wf.load(&WIDE_PI, 1), y));
                t = Wf.div(Wf.sub(Wf.mul(t, cs), sn), Wf.add(cs, Wf.mul(t, sn)));
            }
            if (t.isZero()) return y;
            const q = Wf.sqr(t); // t is below 2^-45
            var s = Wf.of(0);
            var n: i64 = @divTrunc(64 * Wf.words, -2 * t.e) + 2;
            while (n >= 0) : (n -= 1) s = Wf.sub(Wf.divw(Wf.of(1), @intCast(2 * n + 1)), Wf.mul(q, s));
            return Wf.add(y, Wf.mul(t, s));
        }

        /// The angle of the point (xc 10^xq, yc 10^yq), or of (-xc 10^xq, yc 10^yq) if left, in
        /// radians, or divided by pi if pi. Not both are 0. For asin and acos, where one of them is
        /// at most 1 (the other's c and q are not used), the other is the root of 1 less its
        /// square, which is exact for an argument near 1.
        fn angle(fun: WideArc, pi: bool, neg: bool, left: bool, yc: u128, yq: i64, xc: u128, xq: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
            var y = Wf.pow10(Wf.of128(yc), yq);
            var x = Wf.pow10(Wf.of128(xc), xq);
            const one = Wf.of(1);
            if (fun != .ATAN2) {
                const a = if (fun == .ASIN) y else x;
                const c = if (fun == .ASIN) yc else xc;
                const q = if (fun == .ASIN) yq else xq;
                var less = Wf.sub(one, a);
                if ((q <= 0) and (q >= -34)) less = Wf.pow10(Wf.of128(fx.fixedTen(-q) -% c), q); // exact, near 1
                const root = Wf.sqrt(Wf.mul(less, Wf.add(one, a)));
                if (fun == .ASIN) {
                    x = root;
                } else {
                    y = root;
                }
            }
            const dd = Wf.sub(x, y);
            const half = Wf.load(&WIDE_PI, 1);
            var v = if (dd.neg) Wf.sub(half, atan(Wf.div(x, y))) else atan(Wf.div(y, x));
            if (left) v = Wf.sub(Wf.load(&WIDE_PI, 2), v);
            if (pi) v = Wf.div(v, Wf.load(&WIDE_PI, 2));
            v.neg = neg;
            return round(v, WIDE_SAFE, rounding, ctxnull);
        }
    };
}

/// fn of x = (-1)^neg c 10^q, correctly rounded, with every flag. |x| below 10^5 for sinh and
/// cosh; not 0, and inside the domain (acosh: x > 1; atanh: |x| < 1); not an exact result.
pub fn widePrecisionHyperbolic(fun: WideHyperbolic, neg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (WideKernel(6).hyperbolic(fun, neg, c, q, rounding, ctxnull)) |r| return r;
    if (WideKernel(12).hyperbolic(fun, neg, c, q, rounding, ctxnull)) |r| return r;
    verify(false, "12 words round every result");
    return d.D128_QNAN0;
}

/// fn of pi g, g = n 10^-k / 2^a (n nonzero, k at least 1, a 0 or 1) in (0, 1/4], with the sign
/// neg, correctly rounded, with every flag. Never an exact result (d128_trig_pi.zig takes those),
/// and for cos, g at least 10^-18 (d128_trig_pi.zig nudges 1 below that).
pub fn widePrecisionTrigPi(fun: WideTrigPi, neg: bool, n: u128, k: i64, a: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (WideKernel(6).trigPi(fun, neg, n, k, a, rounding, ctxnull)) |r| return r;
    if (WideKernel(12).trigPi(fun, neg, n, k, a, rounding, ctxnull)) |r| return r;
    verify(false, "12 words round every result");
    return d.D128_QNAN0;
}

/// sin, cos or tan of x = (-1)^xneg c 10^q, c nonzero and |x| at least 10^-21, correctly
/// rounded, with every flag.
pub fn widePrecisionTrig(fun: WideTrig, xneg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (WideKernel(6).trig(fun, xneg, c, q, rounding, ctxnull)) |r| return r;
    if (WideKernel(12).trig(fun, xneg, c, q, rounding, ctxnull)) |r| return r;
    verify(false, "12 words round every result");
    return d.D128_QNAN0;
}

/// The angle of the point (x, y), x = (-1)^left xc 10^xq and y = yc 10^yq, in radians, or in
/// half-revolutions if pi, with the sign neg, correctly rounded, with every flag: atan2 (atan is
/// atan2(y, 1)); for asin, y = c 10^q is the argument and x the root of 1 - y^2; for acos, x is
/// |argument| and y the root of 1 - x^2. Not both of x and y are 0; asin and acos of an argument
/// below 1 in magnitude; never an exact result.
pub fn widePrecisionAngle(fun: WideArc, pi: bool, neg: bool, left: bool, yc: u128, yq: i64, xc: u128, xq: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (WideKernel(6).angle(fun, pi, neg, left, yc, yq, xc, xq, rounding, ctxnull)) |r| return r;
    if (WideKernel(12).angle(fun, pi, neg, left, yc, yq, xc, xq, rounding, ctxnull)) |r| return r;
    verify(false, "12 words round every result");
    return d.D128_QNAN0;
}
