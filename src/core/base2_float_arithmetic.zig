// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Base2Float: radix-2 floating point whose significand is bn 64-bit words, bn = 4, 6 or 12
//! (256, 384 or 768 bits). A value is (-1)^neg * 0.w * 2^e, with the top bit of w[bn - 1] set, or
//! zero, with w all 0; e has no fixed range, and there are no subnormals, infinities or NaNs. Not
//! an IEEE 754 format. The operations: add, multiply, divide, square root and times a power of
//! ten, each right to a few last bits. Every function takes the word count bn; a number holds
//! BASE2_FLOAT_WORD_COUNT words whatever its bn, and only the low bn are in use.
//! base2_float_kernel.zig calls with bn = 6, then 12; fixed_point_trig.zig and
//! fixed_point_hyperbolic.zig with bn = 4. Ported from decimal128-c
//! (core/src/Base2FloatArithmetic.h), which ported it from decimal128-c-libbid 648b420
//! (src/bid_wide_impl.h).
//!
//! In Zig: C's unsigned arithmetic wraps (+%, -%) wherever C's does, and the double-precision
//! seeds (toDouble, ofDouble, inv and sqrt's) are C's frexp, ldexp, division and sqrt.

const dpw = @import("../primitive/div_pow10_u64_reciprocal.zig"); // udiv128_pow10, udiv128by64_pow10
const std = @import("std");
const ft = @import("finalize_tte.zig"); // p10lo, bitLen_u64, add64, sub64
const fx = @import("fixed_point_exp_log.zig"); // mul_u64Array, sqr_u64Array, shr_u64Array, neg_u64Array, lo64, hi64

/// The words(bn) of the widest number.
pub const BASE2_FLOAT_WORD_COUNT = 12;

/// A number: the low bn of its BASE2_FLOAT_WORD_COUNT words(bn) are in use.
pub const Base2Float = struct {
    /// The word count bn as an i64.
    pub inline fn words(bn: usize) i64 {
        return @intCast(bn);
    }

    w: [BASE2_FLOAT_WORD_COUNT]u64,
    e: i64,
    neg: bool,

    pub inline fn isZero(bn: usize, a: *const Base2Float) bool {
        return a.w[bn - 1] == 0;
    }

    /// n words(bn), at least bn + 1.
    pub inline fn norm(bn: usize, w: [*]const u64, n: usize, e: i64, neg: bool) Base2Float {
        var r = Base2Float{ .w = [_]u64{0} ** BASE2_FLOAT_WORD_COUNT, .e = 0, .neg = false };
        var top: isize = @as(isize, @intCast(n)) - 1;
        while ((top >= 0) and (w[@intCast(top)] == 0)) top -= 1;
        if (top < 0) return r;
        const sh: i64 = 64 - ft.bitLen_u64(w[@intCast(top)]);
        for (0..bn) |i| {
            const ii: isize = @intCast(i);
            const hi: u64 = if (top - ii >= 0) w[@intCast(top - ii)] else 0;
            const lo: u64 = if (top - ii - 1 >= 0) w[@intCast(top - ii - 1)] else 0;
            r.w[bn - 1 - i] = if (sh == 0) hi else ((hi << @intCast(sh)) | (lo >> @intCast(64 - sh)));
        }
        r.e = e - 64 * (@as(i64, @intCast(n)) - 1 - @as(i64, top)) - sh;
        r.neg = neg;
        return r;
    }

    pub inline fn of(bn: usize, v: i64) Base2Float {
        var w = [_]u64{0} ** (BASE2_FLOAT_WORD_COUNT + 1);
        w[bn] = if (v < 0) @as(u64, 0) -% @as(u64, @bitCast(v)) else @as(u64, @bitCast(v));
        return norm(bn, &w, bn + 1, 64, v < 0);
    }

    pub inline fn of128(bn: usize, c: u128) Base2Float {
        var w = [_]u64{0} ** (BASE2_FLOAT_WORD_COUNT + 1);
        w[bn] = fx.hi64(c);
        w[bn - 1] = fx.lo64(c);
        return norm(bn, &w, bn + 1, 128, false);
    }

    /// Of 12 words(bn).
    pub inline fn load(bn: usize, c: *const [BASE2_FLOAT_WORD_COUNT]u64, e: i64) Base2Float {
        var r = Base2Float{ .w = undefined, .e = e, .neg = false };
        for (0..bn) |i| r.w[i] = c[BASE2_FLOAT_WORD_COUNT - bn + i];
        return r;
    }

    pub inline fn mul(bn: usize, a: Base2Float, b: Base2Float) Base2Float {
        var p: [2 * BASE2_FLOAT_WORD_COUNT]u64 = undefined;
        fx.mul_u64Array(&p, &a.w, bn, &b.w, bn);
        return norm(bn, &p, 2 * bn, a.e + b.e, a.neg != b.neg);
    }

    /// a^2, the same as mul(bn, a, a): the exact square, normalized.
    pub inline fn sqr(bn: usize, a: Base2Float) Base2Float {
        var p: [2 * BASE2_FLOAT_WORD_COUNT]u64 = undefined;
        fx.sqr_u64Array(&p, &a.w, bn);
        return norm(bn, &p, 2 * bn, 2 * a.e, false);
    }

    pub inline fn mulw(bn: usize, a: Base2Float, m: u64) Base2Float {
        var p: [BASE2_FLOAT_WORD_COUNT + 1]u64 = undefined;
        const mw = [1]u64{m};
        fx.mul_u64Array(&p, &mw, 1, &a.w, bn);
        return norm(bn, &p, bn + 1, a.e + 64, a.neg);
    }

    pub inline fn divw(bn: usize, a: Base2Float, dv: u64) Base2Float {
        var q: [BASE2_FLOAT_WORD_COUNT + 2]u64 = undefined;
        var r: u64 = 0;
        var i: usize = bn + 2;
        while (i > 0) {
            i -= 1;
            const t = (@as(u128, r) << 64) | (if (i >= 2) a.w[i - 2] else 0);
            q[i] = @intCast(t / dv);
            r = @intCast(t % dv);
        }
        return norm(bn, &q, bn + 2, a.e, a.neg);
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

    pub fn add(bn: usize, a_in: Base2Float, b_in: Base2Float) Base2Float {
        var a = a_in;
        var b = b_in;
        if (isZero(bn, &a)) return b;
        if (isZero(bn, &b)) return a;
        if (a.e < b.e) {
            const t = a;
            a = b;
            b = t;
        }
        if (a.e - b.e > 64 * (words(bn) + 1)) return a;
        var x = [_]u64{0} ** (BASE2_FLOAT_WORD_COUNT + 2);
        var y = [_]u64{0} ** (BASE2_FLOAT_WORD_COUNT + 2);
        var z: [BASE2_FLOAT_WORD_COUNT + 2]u64 = undefined;
        var c: u64 = 0;
        for (0..bn) |i| {
            x[i + 1] = a.w[i];
            y[i + 1] = b.w[i];
        }
        fx.shr_u64Array(&z, bn + 2, &y, bn + 2, a.e - b.e);
        if (a.neg == b.neg) {
            for (0..bn + 2) |i| {
                const s = ft.add64(x[i], z[i], c);
                x[i] = s.v;
                c = s.c;
            }
            return norm(bn, &x, bn + 2, a.e + 64, a.neg);
        }
        for (0..bn + 2) |i| {
            const s = ft.sub64(x[i], z[i], c);
            x[i] = s.v;
            c = s.c;
        }
        if (c != 0) fx.neg_u64Array(&x, bn + 2);
        return norm(bn, &x, bn + 2, a.e + 64, a.neg != (c != 0));
    }

    pub inline fn sub(bn: usize, a: Base2Float, b: Base2Float) Base2Float {
        return add(bn, a, negate(b));
    }

    /// For |exponent| below 1000.
    pub inline fn toDouble(bn: usize, a: Base2Float) f64 {
        const m = @as(f64, @floatFromInt(a.w[bn - 1])) + @as(f64, @floatFromInt(a.w[bn - 2])) * 0x1p-64;
        const dd = std.math.ldexp(m, @as(i32, @intCast(a.e - 64)));
        return if (a.neg) -dd else dd;
    }

    pub inline fn ofDouble(bn: usize, dd: f64) Base2Float {
        const fr = std.math.frexp(dd);
        const m: i64 = @intFromFloat(std.math.ldexp(fr.significand, 53));
        return scale(of(bn, m), @as(i64, fr.exponent) - 53);
    }

    pub fn inv(bn: usize, a_in: Base2Float) Base2Float {
        var a = a_in;
        const e = a.e;
        a.e = 0;
        var r = ofDouble(bn, 1 / toDouble(bn, a));
        var bits: i64 = 50;
        while (bits < 64 * words(bn)) : (bits *= 2) r = add(bn, r, mul(bn, r, sub(bn, of(bn, 1), mul(bn, a, r))));
        return scale(r, -e);
    }

    pub inline fn div(bn: usize, a: Base2Float, b: Base2Float) Base2Float {
        return mul(bn, a, inv(bn, b));
    }

    /// a / 10^k, k from 0 to 19: divw by 10^k with reciprocal multiplies, no divide
    pub inline fn divPow10w(bn: usize, a: Base2Float, k: i64) Base2Float {
        var q: [BASE2_FLOAT_WORD_COUNT + 2]u64 = undefined;
        var r: u64 = 0;
        var i: usize = bn + 2;
        while (i > 0) {
            i -= 1;
            const qr = dpw.udiv128_pow10(r, if (i >= 2) a.w[i - 2] else 0, k);
            q[i] = qr.q;
            r = qr.r;
        }
        return norm(bn, &q, bn + 2, a.e, a.neg);
    }

    /// a * 10^j
    pub fn pow10(bn: usize, a_in: Base2Float, j: i64) Base2Float {
        var a = a_in;
        var n: i64 = if (j < 0) -j else j;
        if (n <= 76) {
            while (n > 0) : (n -= 19) {
                const t = if (n < 19) n else 19;
                a = if (j < 0) divPow10w(bn, a, t) else mulw(bn, a, ft.p10lo(t));
            }
            return a;
        }
        var r = of(bn, 1);
        var p = of(bn, 10);
        while (n > 0) : (n >>= 1) {
            if ((n & 1) != 0) r = mul(bn, r, p);
            p = sqr(bn, p);
        }
        return if (j < 0) div(bn, a, r) else mul(bn, a, r);
    }

    /// a >= 0
    pub fn sqrt(bn: usize, a_in: Base2Float) Base2Float {
        var a = a_in;
        if (isZero(bn, &a)) return a;
        const half = a.e >> 1;
        a.e &= 1;
        var r = ofDouble(bn, 1 / @sqrt(toDouble(bn, a)));
        var bits: i64 = 50;
        while (bits < 64 * words(bn)) : (bits *= 2) {
            const t = sub(bn, of(bn, 1), mul(bn, a, sqr(bn, r)));
            r = add(bn, r, scale(mul(bn, r, t), -1));
        }
        return scale(mul(bn, a, r), half);
    }
};
