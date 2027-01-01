// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! sinh, cosh and tanh on the fixed-point e^x of fixed_point_exp_log.zig (expCore), asinh,
//! acosh and atanh on its ln(1 + v) (lnCore), with short series near 0 and a 4-word binary
//! floating point (base2_float_arithmetic.zig) between them. Like fixed_point_elementary.zig's
//! functions, each returns the correctly rounded result, with its flags in ctxnull, when its
//! error bound decides the rounding, and null, with no result and no flags, when it does not;
//! the caller then takes the base-2 float kernel (base2_float_kernel.zig).
//!
//! Ported from decimal128-c (core/src/FixedPointHyperbolic.c and
//! core/include/FixedPointHyperbolic.h).
//!
//! Error bounds. A value v with a relative error below 2^-R, rounded to 34 digits (v below
//! 10^34 units, 10^34 < 2^113), is off by less than 2^(113 - R) of a unit: fixedDecimal's
//! window is R - 114. expCore's e^|x| = y 10^k has y in [1, 10) and an error below 6 of its
//! 188 fraction bits, a relative error below 2^-185.4; the 4-word arithmetic adds a few in
//! 2^-250 at each step. lnCore's s = ln v has an absolute error below 6 of its 192 fraction
//! bits, 2^-189.4, all told.
//!
//! In Zig: C's unsigned arithmetic wraps (+%, -%) wherever C's does, and mixed shift, bitwise
//! and arithmetic expressions are parenthesized as C groups them.

const d = @import("d128.zig");
const D128 = d.D128;
const Context = @import("context.zig").Context;
const Round = @import("round.zig").Round;
const finalize = @import("finalize.zig"); // finalizeOverflow_ctxnull
const ft = @import("finalize_tte.zig"); // bitLen_u64, digitLen_u128, sub64
const fx = @import("fixed_point_exp_log.zig"); // ofDecimal_fixed64_256, expCore, expFixed, lnCore, addMultiple
const mpe = @import("multi_precision_elementary.zig"); // powerOfTen128
const fpe = @import("fixed_point_elementary.zig"); // fixedDecimal, roundFixed, fixedNudge
const tables = @import("../primitive/elementary_tables.zig");
const HyperbolicFunction = @import("base2_float_kernel.zig").HyperbolicFunction;
const Base2Float = @import("base2_float_arithmetic.zig").Base2Float;

const Fixed192 = fx.Fixed192;

/// |x| = c 10^q as a 4-word number, from c times or divided by 19 digits at a time: |q| at
/// most 76.
inline fn decimalValue(c: u128, q: i64) Base2Float {
    return Base2Float.pow10(4, Base2Float.of128(4, c), q);
}

/// y 10^k from expCore: y has 188 fraction bits.
inline fn expValue(y: Fixed192, k: i64) Base2Float {
    const w = [5]u64{ 0, 0, y[0], y[1], y[2] };
    return Base2Float.pow10(4, Base2Float.norm(4, &w, 5, 4, false), k);
}

/// v, at least 10^-42 and below 2^128, rounded, its error being below 2^-window of a unit.
fn roundValue(v: Base2Float, window: i64, neg: bool, rounding: Round, ctxnull: ?*Context) ?D128 {
    if (window < 20) return null;
    const m = [5]u64{ 0, v.w[0], v.w[1], v.w[2], v.w[3] }; // v = m / 2^(320 - v.e)
    var guess: i64 = @intFromFloat(@floor((@as(f64, @floatFromInt(v.e)) - 1) * 0.30102999566398120));
    const r = fpe.fixedDecimal(&m, 5, 320 - v.e, &guess, window) orelse return null;
    return fpe.roundFixed(neg, r.z, r.aboveHalf, guess - 33, rounding, ctxnull);
}

/// s = ln v, for v at least 1: 192 fraction bits and a whole word.
inline fn lnOfValue(s: *[4]u64, v: Base2Float) void {
    // v = 2^(e - 1) (1 + f), f being the 192 bits after the first
    var f = [3]u64{ (v.w[1] << 1) | (v.w[0] >> 63), (v.w[2] << 1) | (v.w[1] >> 63), (v.w[3] << 1) | (v.w[2] >> 63) };
    s.* = .{ 0, 0, 0, 0 };
    fx.addMultiple(s, &tables.FIXED_LN2, 0, v.e - 1);
    fx.lnCore(&f, s);
}

/// s = ln 2|x| for |x| = c 10^q at least 10^30, which is asinh |x| and acosh |x| but for
/// 1/(4x^2), below 2^-199.
inline fn lnOfTwice(s: *[4]u64, c: u128, q: i64) void {
    const e: i64 = (if (fx.hi64(c) != 0) 64 + ft.bitLen_u64(fx.hi64(c)) else ft.bitLen_u64(fx.lo64(c))) - 1;
    const cf: u128 = if (e == 0) 0 else c << @intCast(128 - e); // c = 2^e (1 + v)
    var v = [3]u64{ 0, fx.lo64(cf), fx.hi64(cf) };
    s.* = .{ 0, 0, 0, 0 };
    fx.addMultiple(s, &tables.FIXED_LN10, 2, q);
    fx.addMultiple(s, &tables.FIXED_LN2, 0, e + 1);
    fx.lnCore(&v, s);
}

/// s, a logarithm with an absolute error below 2^-189.4 and at least 2^-190, or, when halve,
/// half of it, rounded.
fn roundLog(s: *[4]u64, halve: bool, neg: bool, rounding: Round, ctxnull: ?*Context) ?D128 {
    var top: usize = 3;
    while ((top > 0) and (s[top] == 0)) top -= 1;
    var b: i64 = 64 * @as(i64, @intCast(top)) + ft.bitLen_u64(s[top]); // s is in [2^(b - 193), 2^(b - 192)): R = b - 4
    if (halve) {
        for (0..3) |i| s[i] = (s[i] >> 1) | (s[i + 1] << 63);
        s[3] >>= 1;
        b -= 1;
    }
    var window = b - 118;
    if (window < 20) return null;
    if (window > 100) window = 100;
    var guess: i64 = @intFromFloat(@floor(@as(f64, @floatFromInt(b - 193)) * 0.30102999566398120));
    const r = fpe.fixedDecimal(s, 4, 192, &guess, window) orelse return null;
    return fpe.roundFixed(neg, r.z, r.aboveHalf, guess - 33, rounding, ctxnull);
}

/// The odd series near 0, for |x| below 2^-16: seven terms leave out less than 2^-224 of it.
/// sinh x / x = 1 + x^2/3! + x^4/5! + ...
fn sinhOverX(x2: Base2Float) Base2Float {
    const one = Base2Float.of(4, 1);
    var s = one;
    var n: u64 = 7;
    while (n >= 1) : (n -= 1) s = Base2Float.add(4, one, Base2Float.divw(4, Base2Float.mul(4, x2, s), (2 * n) * (2 * n + 1)));
    return s;
}

/// cosh x = 1 + x^2/2! + x^4/4! + ...
fn coshSeries(x2: Base2Float) Base2Float {
    const one = Base2Float.of(4, 1);
    var s = one;
    var n: u64 = 7;
    while (n >= 1) : (n -= 1) s = Base2Float.add(4, one, Base2Float.divw(4, Base2Float.mul(4, x2, s), (2 * n - 1) * (2 * n)));
    return s;
}

/// asinh x / x = 1 - x^2/6 + 3x^4/40 - ..., the ratio of the terms being
/// -x^2 (2n - 1)^2 / (2n (2n + 1))
fn asinhOverX(x2: Base2Float) Base2Float {
    const one = Base2Float.of(4, 1);
    var s = one;
    var n: u64 = 7;
    while (n >= 1) : (n -= 1) {
        s = Base2Float.sub(4, one, Base2Float.divw(4, Base2Float.mulw(4, Base2Float.mul(4, x2, s), (2 * n - 1) * (2 * n - 1)), (2 * n) * (2 * n + 1)));
    }
    return s;
}

/// atanh x / x = 1 + x^2/3 + x^4/5 + ..., the ratio of the terms being x^2 (2n - 1) / (2n + 1)
fn atanhOverX(x2: Base2Float) Base2Float {
    const one = Base2Float.of(4, 1);
    var s = one;
    var n: u64 = 7;
    while (n >= 1) : (n -= 1) s = Base2Float.add(4, one, Base2Float.divw(4, Base2Float.mulw(4, Base2Float.mul(4, x2, s), 2 * n - 1), 2 * n + 1));
    return s;
}

/// The series near 0. Each 4-word step is low by less than 2^-255 of its value, and the
/// series leave out less than 2^-224: R is above 244, so the window can be 130. It must be
/// that wide for a short x, whose first terms can be exact in 34 digits:
/// cosh 4E-16 = 1 + 8E-32 + 6.7E-64.
fn nearZero(fun: HyperbolicFunction, neg: bool, x: Base2Float, rounding: Round, ctxnull: ?*Context) ?D128 {
    const x2 = Base2Float.sqr(4, x);
    const v = switch (fun) {
        .HYPERBOLIC_FUNCTION_SINH => Base2Float.mul(4, x, sinhOverX(x2)),
        .HYPERBOLIC_FUNCTION_COSH => coshSeries(x2),
        .HYPERBOLIC_FUNCTION_TANH => Base2Float.div(4, Base2Float.mul(4, x, sinhOverX(x2)), coshSeries(x2)),
        .HYPERBOLIC_FUNCTION_ASINH => Base2Float.mul(4, x, asinhOverX(x2)),
        else => Base2Float.mul(4, x, atanhOverX(x2)), // atanh
    };
    return roundValue(v, 130, neg, rounding, ctxnull);
}

/// sinh, cosh and tanh
fn expBased(fun: HyperbolicFunction, neg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    var o: [5]u64 = undefined;
    fx.ofDecimal_fixed64_256(&o, c, q); // |x|, below 10^5 here, and at least 10^-20
    if ((o[4] == 0) and ((o[3] >> 48) == 0)) { // below 2^-16
        return nearZero(fun, neg, decimalValue(c, q), rounding, ctxnull);
    }
    if (fun == .HYPERBOLIC_FUNCTION_TANH) {
        if (o[4] >= 40) { // 1 - 2e^-2|x| (1 - ...), and 2e^-80 is below half a unit below 1
            return fpe.fixedNudge(neg, 1, 0, false, rounding, ctxnull);
        }
        // tanh |x| = 1 - 2 / (e^2|x| + 1). With t its value, the error is below 2^-185.3 (1 - t):
        // R = 184.3 + t.e.
        var i: usize = 4;
        while (i > 0) : (i -= 1) o[i] = (o[i] << 1) | (o[i - 1] >> 63);
        o[0] <<= 1;
        const core = fx.expCore(&o, false) orelse return null;
        const one = Base2Float.of(4, 1);
        const t = Base2Float.sub(4, one, Base2Float.scale(Base2Float.inv(4, Base2Float.add(4, expValue(core.y, core.k), one)), 1));
        return roundValue(t, 69 + t.e, neg, rounding, ctxnull);
    }
    if (o[4] >= 70) { // e^|x| / 2 = e^(|x| - ln 2): e^-|x| is below 2^-89 of a unit, and expFixed's error 2^-75
        if (o[4] >= 14200) { // e^14200 / 2 is above 10^6166
            return finalize.finalizeOverflow_ctxnull(neg, rounding, ctxnull);
        }
        var b: u64 = 0;
        for (0..4) |i| {
            const s = ft.sub64(o[i], tables.FIXED_LN2[i], b);
            o[i] = s.v;
            b = s.c;
        }
        o[4] -= b;
        const r = fx.expFixed(&o, false, 0, false, 74) orelse return null;
        return fpe.roundFixed(neg, r.z, r.aboveHalf, r.e10, rounding, ctxnull);
    }
    // (e^|x| -+ e^-|x|) / 2. The error of each is below 2^-185.4 of it: for the difference d
    // and the sum s, below 2^-185.4 s, so R = 184.4 - (s.e - d.e).
    var o2 = o;
    const c1 = fx.expCore(&o, false) orelse return null;
    const c2 = fx.expCore(&o2, true) orelse return null;
    const e1 = expValue(c1.y, c1.k);
    const e2 = expValue(c2.y, c2.k);
    const sum = Base2Float.add(4, e1, e2);
    if (fun == .HYPERBOLIC_FUNCTION_COSH) return roundValue(Base2Float.scale(sum, -1), 69, false, rounding, ctxnull);
    const df = Base2Float.sub(4, e1, e2);
    return roundValue(Base2Float.scale(df, -1), 69 - (sum.e - df.e), neg, rounding, ctxnull);
}

/// asinh, acosh and atanh
fn lnBased(fun: HyperbolicFunction, neg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    const sci = q + ft.digitLen_u128(fx.lo64(c), fx.hi64(c)) - 1;
    var s: [4]u64 = undefined;
    if (sci >= 30) { // asinh or acosh: ln 2|x|
        lnOfTwice(&s, c, q);
        return roundLog(&s, false, neg, rounding, ctxnull);
    }
    const x = decimalValue(c, q);
    const one = Base2Float.of(4, 1);
    if ((fun != .HYPERBOLIC_FUNCTION_ACOSH) and (x.e <= -16)) return nearZero(fun, neg, x, rounding, ctxnull); // below 2^-16
    if (fun == .HYPERBOLIC_FUNCTION_ASINH) {
        lnOfValue(&s, Base2Float.add(4, x, Base2Float.sqrt(4, Base2Float.add(4, Base2Float.sqr(4, x), one)))); // ln(|x| + sqrt(x^2 + 1))
        return roundLog(&s, false, neg, rounding, ctxnull);
    }
    // |x - 1|, exactly when q is from -34 to 0
    var less = if ((q <= 0) and (q >= -34))
        decimalValue(if (c < mpe.powerOfTen128(-q)) mpe.powerOfTen128(-q) - c else c - mpe.powerOfTen128(-q), q)
    else
        Base2Float.sub(4, x, one);
    less.neg = false;
    if ((fun == .HYPERBOLIC_FUNCTION_ACOSH) and (less.e <= -16)) { // d = x - 1 below 2^-16: 2 asinh sqrt(d/2), as nearZero
        const half = Base2Float.scale(less, -1);
        const y = Base2Float.sqrt(4, half);
        return roundValue(Base2Float.scale(Base2Float.mul(4, y, asinhOverX(half)), 1), 130, false, rounding, ctxnull);
    }
    if (fun == .HYPERBOLIC_FUNCTION_ACOSH) { // ln(1 + d + sqrt(d (d + 2))), d = x - 1
        lnOfValue(&s, Base2Float.add(4, one, Base2Float.add(4, less, Base2Float.sqrt(4, Base2Float.mul(4, less, Base2Float.add(4, less, Base2Float.of(4, 2)))))));
        return roundLog(&s, false, false, rounding, ctxnull);
    }
    lnOfValue(&s, Base2Float.div(4, Base2Float.add(4, one, x), less)); // atanh: ln((1 + |x|) / (1 - |x|)) / 2
    return roundLog(&s, true, neg, rounding, ctxnull);
}

/// fn of x = (-1)^neg c 10^q, for the x that base2FloatHyperbolic takes and with |x| at
/// least 10^-20 (d128_hyperbolic.zig nudges smaller ones); tanh's |x| is below 100.
pub fn fixedPointHyperbolic(fun: HyperbolicFunction, neg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    if ((fun == .HYPERBOLIC_FUNCTION_SINH) or (fun == .HYPERBOLIC_FUNCTION_COSH) or (fun == .HYPERBOLIC_FUNCTION_TANH)) {
        return expBased(fun, neg, c, q, rounding, ctxnull);
    }
    return lnBased(fun, neg, c, q, rounding, ctxnull);
}
