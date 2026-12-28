// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Base2Float256, Base2Float384 and Base2Float768: radix-2 floating point whose significand
//! is 4, 6 or 12 64-bit words (BN); the number is the significand width in bits. A value is
//! (-1)^neg * 0.w * 2^e, with the top bit of w set, or zero, with w all 0; e has no fixed range,
//! and there are no subnormals, infinities or NaNs. Not an IEEE 754 format.
//! The operations: add, multiply, divide, square root and times a power of ten, each right to a
//! few last bits. Base2FloatArithmetic(BN) is the number type of BN words, with its operations as
//! methods: base2_float_kernel.zig takes it at 6 and 12 words (Base2Float384 and Base2Float768),
//! fixed_point_trig.zig and fixed_point_hyperbolic.zig at 4 (Base2Float256). Ported from
//! decimal128-c (core/src/Base2FloatBody.h, which C includes once for each width and names
//! name_base2Float<bits>), which ported it from decimal128-c-libbid 648b420 (src/bid_wide_impl.h).
//!
//! In Zig: C's unsigned arithmetic wraps (+%, -%) wherever C's does, and the double-precision
//! seeds (toDouble, ofDouble, inv and sqrt's) are C's frexp, ldexp, division and sqrt.

const dpw = @import("../primitive/div_pow10_word_reciprocal.zig"); // udiv128_pow10, udiv128by64_pow10
const std = @import("std");
const ft = @import("finalize_tte.zig"); // p10lo, bitLen_u64, add64, sub64
const fx = @import("fixed_point_exp_log.zig"); // wordsMultiply, wordsSquare, wordsShiftRight, wordsNegate, low64, high64

pub fn Base2FloatArithmetic(comptime BN: usize) type {
    return struct {
        const Base2Float = @This();
        /// The number of words, as C's BN.
        pub const words: i64 = @intCast(BN);

        w: [BN]u64,
        e: i64,
        neg: bool,

        pub inline fn isZero(a: *const Base2Float) bool {
            return a.w[BN - 1] == 0;
        }

        /// n words, at least BN + 1.
        pub inline fn norm(w: [*]const u64, n: usize, e: i64, neg: bool) Base2Float {
            var r = Base2Float{ .w = [_]u64{0} ** BN, .e = 0, .neg = false };
            var top: isize = @as(isize, @intCast(n)) - 1;
            while ((top >= 0) and (w[@intCast(top)] == 0)) top -= 1;
            if (top < 0) return r;
            const sh: i64 = 64 - ft.bitLen_u64(w[@intCast(top)]);
            for (0..BN) |i| {
                const ii: isize = @intCast(i);
                const hi: u64 = if (top - ii >= 0) w[@intCast(top - ii)] else 0;
                const lo: u64 = if (top - ii - 1 >= 0) w[@intCast(top - ii - 1)] else 0;
                r.w[BN - 1 - i] = if (sh == 0) hi else ((hi << @intCast(sh)) | (lo >> @intCast(64 - sh)));
            }
            r.e = e - 64 * (@as(i64, @intCast(n)) - 1 - @as(i64, top)) - sh;
            r.neg = neg;
            return r;
        }

        pub inline fn of(v: i64) Base2Float {
            var w = [_]u64{0} ** (BN + 1);
            w[BN] = if (v < 0) @as(u64, 0) -% @as(u64, @bitCast(v)) else @as(u64, @bitCast(v));
            return norm(&w, BN + 1, 64, v < 0);
        }

        pub inline fn of128(c: u128) Base2Float {
            var w = [_]u64{0} ** (BN + 1);
            w[BN] = fx.high64(c);
            w[BN - 1] = fx.low64(c);
            return norm(&w, BN + 1, 128, false);
        }

        /// Of 12 words.
        pub inline fn load(c: *const [12]u64, e: i64) Base2Float {
            var r = Base2Float{ .w = undefined, .e = e, .neg = false };
            for (0..BN) |i| r.w[i] = c[12 - BN + i];
            return r;
        }

        pub inline fn mul(a: Base2Float, b: Base2Float) Base2Float {
            var p: [2 * BN]u64 = undefined;
            fx.wordsMultiply(&p, &a.w, BN, &b.w, BN);
            return norm(&p, 2 * BN, a.e + b.e, a.neg != b.neg);
        }

        /// a^2, the same as mul(a, a): the exact square, normalized.
        pub inline fn sqr(a: Base2Float) Base2Float {
            var p: [2 * BN]u64 = undefined;
            fx.wordsSquare(&p, &a.w, BN);
            return norm(&p, 2 * BN, 2 * a.e, false);
        }

        pub inline fn mulw(a: Base2Float, m: u64) Base2Float {
            var p: [BN + 1]u64 = undefined;
            const mw = [1]u64{m};
            fx.wordsMultiply(&p, &mw, 1, &a.w, BN);
            return norm(&p, BN + 1, a.e + 64, a.neg);
        }

        pub inline fn divw(a: Base2Float, dv: u64) Base2Float {
            var q: [BN + 2]u64 = undefined;
            var r: u64 = 0;
            var i: usize = BN + 2;
            while (i > 0) {
                i -= 1;
                const t = (@as(u128, r) << 64) | (if (i >= 2) a.w[i - 2] else 0);
                q[i] = @intCast(t / dv);
                r = @intCast(t % dv);
            }
            return norm(&q, BN + 2, a.e, a.neg);
        }

        pub inline fn negate(a_in: Base2Float) Base2Float {
            var a = a_in;
            a.neg = !a.neg;
            return a;
        }

        pub inline fn scale(a_in: Base2Float, n: i64) Base2Float {
            var a = a_in;
            a.e += n;
            return a;
        }

        pub fn add(a_in: Base2Float, b_in: Base2Float) Base2Float {
            var a = a_in;
            var b = b_in;
            if (a.isZero()) return b;
            if (b.isZero()) return a;
            if (a.e < b.e) {
                const t = a;
                a = b;
                b = t;
            }
            if (a.e - b.e > 64 * (words + 1)) return a;
            var x = [_]u64{0} ** (BN + 2);
            var y = [_]u64{0} ** (BN + 2);
            var z: [BN + 2]u64 = undefined;
            var c: u64 = 0;
            for (0..BN) |i| {
                x[i + 1] = a.w[i];
                y[i + 1] = b.w[i];
            }
            fx.wordsShiftRight(&z, BN + 2, &y, BN + 2, a.e - b.e);
            if (a.neg == b.neg) {
                for (0..BN + 2) |i| {
                    const s = ft.add64(x[i], z[i], c);
                    x[i] = s.v;
                    c = s.c;
                }
                return norm(&x, BN + 2, a.e + 64, a.neg);
            }
            for (0..BN + 2) |i| {
                const s = ft.sub64(x[i], z[i], c);
                x[i] = s.v;
                c = s.c;
            }
            if (c != 0) fx.wordsNegate(&x, BN + 2);
            return norm(&x, BN + 2, a.e + 64, a.neg != (c != 0));
        }

        pub inline fn sub(a: Base2Float, b: Base2Float) Base2Float {
            return add(a, negate(b));
        }

        /// For |exponent| below 1000.
        pub inline fn toDouble(a: Base2Float) f64 {
            const m = @as(f64, @floatFromInt(a.w[BN - 1])) + @as(f64, @floatFromInt(a.w[BN - 2])) * 0x1p-64;
            const dd = std.math.ldexp(m, @as(i32, @intCast(a.e - 64)));
            return if (a.neg) -dd else dd;
        }

        pub inline fn ofDouble(dd: f64) Base2Float {
            const fr = std.math.frexp(dd);
            const m: i64 = @intFromFloat(std.math.ldexp(fr.significand, 53));
            return scale(of(m), @as(i64, fr.exponent) - 53);
        }

        pub fn inv(a_in: Base2Float) Base2Float {
            var a = a_in;
            const e = a.e;
            a.e = 0;
            var r = ofDouble(1 / toDouble(a));
            var bits: i64 = 50;
            while (bits < 64 * words) : (bits *= 2) r = add(r, mul(r, sub(of(1), mul(a, r))));
            return scale(r, -e);
        }

        pub inline fn div(a: Base2Float, b: Base2Float) Base2Float {
            return mul(a, inv(b));
        }

        /// a * 10^j
        /// a / 10^k, k from 0 to 19: divw by 10^k with reciprocal multiplies, no divide
        pub inline fn divPow10w(a: Base2Float, k: i64) Base2Float {
            var q: [BN + 2]u64 = undefined;
            var r: u64 = 0;
            var i: usize = BN + 2;
            while (i > 0) {
                i -= 1;
                const qr = dpw.udiv128_pow10(r, if (i >= 2) a.w[i - 2] else 0, k);
                q[i] = qr.q;
                r = qr.r;
            }
            return norm(&q, BN + 2, a.e, a.neg);
        }

        pub fn pow10(a_in: Base2Float, j: i64) Base2Float {
            var a = a_in;
            var n: i64 = if (j < 0) -j else j;
            if (n <= 76) {
                while (n > 0) : (n -= 19) {
                    const t = if (n < 19) n else 19;
                    a = if (j < 0) divPow10w(a, t) else mulw(a, ft.p10lo(t));
                }
                return a;
            }
            var r = of(1);
            var p = of(10);
            while (n > 0) : (n >>= 1) {
                if ((n & 1) != 0) r = mul(r, p);
                p = sqr(p);
            }
            return if (j < 0) div(a, r) else mul(a, r);
        }

        /// a >= 0
        pub fn sqrt(a_in: Base2Float) Base2Float {
            var a = a_in;
            if (a.isZero()) return a;
            const half = a.e >> 1;
            a.e &= 1;
            var r = ofDouble(1 / @sqrt(toDouble(a)));
            var bits: i64 = 50;
            while (bits < 64 * words) : (bits *= 2) {
                const t = sub(of(1), mul(a, sqr(r)));
                r = add(r, scale(mul(r, t), -1));
            }
            return scale(mul(a, r), half);
        }
    };
}
