//! The wide-precision kernel: binary floating point of 6, then 12, 64-bit words, for the
//! results the fixed-point paths cannot decide. Slow, simple and right: ported from
//! decimal128-c (core/src/WidePrecisionKernel.c, core/src/WidePrecisionKernelBody.h and
//! core/include/WidePrecisionKernel.h), which ported it from decimal128-c-libbid 648b420
//! (src/bid_wide.c, src/bid_wide_impl.h), which checks it against a 20,000-bit oracle: exp,
//! ln, the rounding test and the hyperbolic functions; its trig functions follow with their
//! own step. C includes its body once for each BN (6 and 12); here WideKernel(BN) is the
//! same functions on WidePrecisionArithmetic(BN) (wide_precision_arithmetic.zig).
//! Each operation is right to a few last bits; WIDE_SAFE leaves 80 bits for all of them.
//!
//! In Zig: C's unsigned arithmetic wraps (+%, -%) wherever C's does, and the double-precision
//! seeds and estimates (floor, log) are C's.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const Context = @import("context.zig").Context;
const Round = @import("round.zig").Round;
const finalize = @import("finalize.zig"); // finalize_128_ctxnull
const residue = @import("../primitive/residue.zig");
const U128 = @import("../primitive/u128.zig").U128;
const fx = @import("fixed_point_exp_log.zig"); // fixedTen, wordsToUnsigned128, wordsShiftRight
const verify = @import("../verify.zig").verify;
const WIDE_LN2 = @import("wide_precision_tables.zig").WIDE_LN2;
const WidePrecisionArithmetic = @import("wide_precision_arithmetic.zig").WidePrecisionArithmetic;

pub const WideHyperbolic = enum { SINH, COSH, TANH, ASINH, ACOSH, ATANH };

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
            for (0..12) |_| s = Wf.mul(s, s);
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
                    const sq = if (fun == .ACOSH) Wf.mul(less, Wf.add(x, one)) else Wf.add(Wf.mul(x, x), one);
                    v = ln(Wf.add(x, Wf.sqrt(sq)));
                }
                if (v.e < 0) safe += v.e - 1; // the logarithm of a value near 1
            }
            v.neg = neg;
            return round(v, safe, rounding, ctxnull);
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
