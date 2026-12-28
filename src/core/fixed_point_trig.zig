// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The half-revolution kernels in fixed point: sin and cos of pi g from a table of step 1/1024
//! and short series in 192 bits; for g below 2^-12 the series alone, on pi g normalized; tan and
//! cot as sin times a Newton reciprocal of cos, and the reverse. Like
//! fixed_point_hyperbolic.zig's function, each returns the correctly rounded result, with its
//! flags in ctxnull, when its error bound decides the rounding, and null, with no result and no
//! flags, when it does not; the caller then takes the base-2 float kernel
//! (base2_float_kernel.zig: base2FloatTrigPi, base2FloatTrig, base2FloatAngle).
//!
//! The inverse functions: the angle of a point (x, y) from a table of atan((2j + 1)/128), j from
//! 0 to 63, one division and a short series; for y/x below 2^-11 the series alone; asin and acos
//! through the root of 1 - a^2 by a Newton reciprocal root.
//!
//! Ported from decimal128-c (core/src/FixedPointTrig.c and core/include/FixedPointTrig.h); the
//! tables are in fixed_point_trig_tables.zig.
//!
//! In Zig: C's unsigned arithmetic wraps (+%, -%, *%) wherever C's does, the 192-bit fractions
//! (C's F3, f3_*) are fixed_point_exp_log.zig's FixedThreeWords and fixedAdd, fixedSubtract,
//! fixedMultiply and fixedSquare, and the double-precision seeds and estimates (floor, sqrt) are
//! C's.

const dpw = @import("../primitive/div_pow10_word_reciprocal.zig"); // udiv128_pow10, udiv128by64_pow10
const d = @import("d128.zig");
const D128 = d.D128;
const Context = @import("context.zig").Context;
const Round = @import("round.zig").Round;
const ft = @import("finalize_tte.zig"); // bitLen_u64, digitLen_u128, p10lo, sub64
const fx = @import("fixed_point_exp_log.zig"); // FixedThreeWords, fixed*, words*, fixedTen
const fpe = @import("fixed_point_elementary.zig"); // fixedDecimal, roundFixed, fixedNudge
const tables = @import("../primitive/elementary_tables.zig"); // FIXED_FACT, FIXED_P10, FIXED_P10_SHIFT
const tt = @import("fixed_point_trig_tables.zig");
const BASE2_FLOAT_PI = @import("base2_float_tables.zig").BASE2_FLOAT_PI;
const base2_float_kernel = @import("base2_float_kernel.zig");
const TrigPiFunction = base2_float_kernel.TrigPiFunction;
const TrigFunction = base2_float_kernel.TrigFunction;
const Base2Float = @import("base2_float_arithmetic.zig").Base2FloatArithmetic(4);

const FixedThreeWords = fx.FixedThreeWords;
const fixedMultiply = fx.fixedMultiply;
const fixedSquare = fx.fixedSquare;
const fixedSubtract = fx.fixedSubtract;
const low64 = fx.low64;
const high64 = fx.high64;
const ZERO: FixedThreeWords = .{ 0, 0, 0 };
const ALL_ONES: FixedThreeWords = .{ ~@as(u64, 0), ~@as(u64, 0), ~@as(u64, 0) };

inline fn add(a: FixedThreeWords, b: FixedThreeWords) FixedThreeWords {
    var none: u64 = 0;
    return fx.fixedAdd(a, b, &none);
}

/// v times 10^e10, v at least 10^-42 and below 2^128, rounded, its relative error being below
/// 2^-(window + 114) (a 34-digit value is below 2^113 units).
fn roundValue(v: Base2Float, e10: i64, window: i64, neg: bool, rounding: Round, ctxnull: ?*Context) ?D128 {
    const m = [5]u64{ 0, v.w[0], v.w[1], v.w[2], v.w[3] }; // v = m / 2^(320 - v.e)
    var guess: i64 = @intFromFloat(@floor((@as(f64, @floatFromInt(v.e)) - 1) * 0.30102999566398120));
    const r = fpe.fixedDecimal(&m, 5, 320 - v.e, &guess, window) orelse return null;
    return fpe.roundFixed(neg, r.z, r.aboveHalf, guess - 33 + e10, rounding, ctxnull);
}

/// sin t / t = 1 - t^2/3! + t^4/5! - ..., for t below 2^-9.9: ten terms leave out less than
/// 2^-250.
fn sinOverT(t2: Base2Float) Base2Float {
    const one = Base2Float.of(1);
    var s = one;
    var n: u64 = 10;
    while (n >= 1) : (n -= 1) s = Base2Float.sub(one, Base2Float.divw(Base2Float.mul(t2, s), (2 * n) * (2 * n + 1)));
    return s;
}

/// cos t = 1 - t^2/2! + t^4/4! - ...
fn cosSeries(t2: Base2Float) Base2Float {
    const one = Base2Float.of(1);
    var s = one;
    var n: u64 = 10;
    while (n >= 1) : (n -= 1) s = Base2Float.sub(one, Base2Float.divw(Base2Float.mul(t2, s), (2 * n - 1) * (2 * n)));
    return s;
}

/// The 192-bit fraction a shifted left by 2, its top 2 bits being 0.
inline fn fixedShiftLeft2(a: FixedThreeWords) FixedThreeWords {
    return .{ a[0] << 2, (a[1] << 2) | (a[0] >> 62), (a[2] << 2) | (a[1] >> 62) };
}

inline fn fixedShiftLeft1(a: FixedThreeWords) FixedThreeWords {
    return .{ a[0] << 1, (a[1] << 1) | (a[0] >> 63), (a[2] << 1) | (a[1] >> 63) };
}

/// a shifted left by z, 0 <= z < 64, its top z bits being 0.
inline fn fixedShiftLeft(a: FixedThreeWords, z: i64) FixedThreeWords {
    if (z == 0) return a;
    const l: u6 = @intCast(z);
    const r: u6 = @intCast(64 - z);
    return .{ a[0] << l, (a[1] << l) | (a[0] >> r), (a[2] << l) | (a[1] >> r) };
}

/// s at least 0
inline fn fixedShiftRight(a: FixedThreeWords, s: i64) FixedThreeWords {
    var r: FixedThreeWords = undefined;
    fx.wordsShiftRight(&r, 3, &a, 3, s);
    return r;
}

/// 1/(2d) for d in [0.5, 1), in (0.5, 1): two Newton steps from a double, 53 -> 106 -> 212
/// bits. Each step is at most the true value (1/d (1 - (1 - dY)^2)), and the products are low,
/// so Y never passes 1. The result is low by below 4 last bits.
fn halfReciprocal(dv: FixedThreeWords) FixedThreeWords {
    const y: f64 = 0.5 / (@as(f64, @floatFromInt(dv[2])) * 0x1p-64 + @as(f64, @floatFromInt(dv[1])) * 0x1p-128);
    var r: FixedThreeWords = .{ 0, 0, if (y >= 1) ~@as(u64, 0) else @as(u64, @intFromFloat(y * 0x1p64)) };
    const half: FixedThreeWords = .{ 0, 0, @as(u64, 1) << 63 };
    for (0..2) |_| { // r += 2 r (1/2 - d r)
        const p = fixedMultiply(dv, r);
        if ((p[2] >> 63) != 0) {
            r = fixedSubtract(r, fixedShiftLeft1(fixedMultiply(r, fixedSubtract(p, half))));
        } else {
            r = add(r, fixedShiftLeft1(fixedMultiply(r, fixedSubtract(half, p))));
        }
    }
    return r;
}

/// From s2 = s^2, below 2^-16.7: p = 1/3! - s^2/5! + ... + s^14/17! and q = 1/2! - s^2/4! + ...
/// + s^14/16!, so that sin s = s - s s^2 p and vers s = 1 - cos s = s^2 q. They leave out
/// s^19/19! and s^18/18!, below 2^-215 and 2^-202, and are low by below 4 last bits.
inline fn sinVersSeries(s2: FixedThreeWords, p: *FixedThreeWords, q: *FixedThreeWords) void {
    p.* = tables.FIXED_FACT[17];
    q.* = tables.FIXED_FACT[16];
    var i: usize = 15;
    while (i >= 3) : (i -= 2) p.* = fixedSubtract(tables.FIXED_FACT[i], fixedMultiply(s2, p.*));
    i = 14;
    while (i >= 2) : (i -= 2) q.* = fixedSubtract(tables.FIXED_FACT[i], fixedMultiply(s2, q.*));
}

/// The rotation by an angle A of the table: from sin s and vers s = 1 - cos s to sin(A + s) and
/// vers(A + s), with sin A and vers A from the table.
///   sin(A + s) = sin A - sin A vers s + sin s - vers A sin s
///   vers(A + s) = vers A + vers s - vers A vers s + sin A sin s
/// Every term is in [0, 1), and the sums are too; FixedThreeWords arithmetic wraps, so the order is free.
inline fn rotate(sa: FixedThreeWords, va: FixedThreeWords, sn: *FixedThreeWords, vs: *FixedThreeWords) void {
    const s = add(fixedSubtract(sa, fixedMultiply(sa, vs.*)), fixedSubtract(sn.*, fixedMultiply(va, sn.*)));
    const v = add(fixedSubtract(add(va, vs.*), fixedMultiply(va, vs.*)), fixedMultiply(sa, sn.*));
    sn.* = s;
    vs.* = v;
}

/// m / 2^sh times 10^e10, m three words, rounded: sh at least 0 is made at least 192 by three
/// words below m. A negative sh (from a large tan or cot) leaves m / 2^sh a whole number, with
/// no fraction bits to round by: fixedDecimal, which cannot take that shift, would decline it,
/// below 10^34 as within any window of 0 and above it as more than 34 digits. It is declined
/// here.
fn roundWords(m: FixedThreeWords, sh: i64, e10: i64, window: i64, neg: bool, rounding: Round, ctxnull: ?*Context) ?D128 {
    if (sh < 0) return null;
    const w = [6]u64{ 0, 0, 0, m[0], m[1], m[2] };
    const top: i64 = if (m[2] != 0) 128 + ft.bitLen_u64(m[2]) else if (m[1] != 0) 64 + ft.bitLen_u64(m[1]) else ft.bitLen_u64(m[0]);
    var guess: i64 = @intFromFloat(@floor(@as(f64, @floatFromInt(top - sh - 1)) * 0.30102999566398120));
    const r = fpe.fixedDecimal(&w, 6, sh + 192, &guess, window) orelse return null;
    return fpe.roundFixed(neg, r.z, r.aboveHalf, guess - 33 + e10, rounding, ctxnull);
}

/// fn of pi g for the g that base2FloatTrigPi takes: for cos, at least 10^-18.
pub fn fixedPointTrigPi(fun: TrigPiFunction, neg: bool, n: u128, k: i64, a: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    const sci = ft.digitLen_u128(low64(n), high64(n)) - k; // g is below 10^sci
    if (sci <= -40) { // the series' second term is below 10^-79 of the first
        if ((fun != .TRIG_PI_FUNCTION_SIN) and (fun != .TRIG_PI_FUNCTION_TAN)) return null; // not taken: see the caller
        // pi n / 2^a / 100, times 10^(2 - k), below 10^33 for fixedDecimal: sin a little below,
        // tan a little above
        const v = Base2Float.divPow10w(Base2Float.scale(Base2Float.mul(Base2Float.load(&BASE2_FLOAT_PI, 2), Base2Float.of128(n)), -a), 2);
        return roundValue(v, 2 - k, 130, neg, rounding, ctxnull);
    }
    var o: [7]u64 = undefined;
    const sh = fx.wordsDecimal(&o, n, -k) + a; // g = o / 2^sh, o at least 2^255
    return trigPiOfWords(fun, neg, &o, 7, sh, 250, rounding, ctxnull);
}

/// fn of pi g, g = o / 2^sh in (0, 1/4], o of no words (at most 10) and at least 2^255, its
/// relative error below 2^-rel.
fn trigPiOfWords(fun: TrigPiFunction, neg: bool, o: [*]const u64, no: usize, sh: i64, rel: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    // sin pi g = sn / 2^(192 + zs), vers pi g = vs / 2^192
    var sn: FixedThreeWords = undefined;
    var vs: FixedThreeWords = undefined;
    var p: FixedThreeWords = undefined;
    var q: FixedThreeWords = undefined;
    var zs: i64 = undefined;
    var top: usize = no - 1;
    while (o[top] == 0) top -= 1;
    const bits: i64 = 64 * @as(i64, @intCast(top)) + ft.bitLen_u64(o[top]); // g in [2^(bits - 1 - sh), 2^(bits - sh))
    const zg = sh - bits; // g = G 2^-zg, G in [1/2, 1)
    if ((fun == .TRIG_PI_FUNCTION_COS) and (zg >= 61)) { // 1 - (pi g)^2/2, below a tenth of a unit from 1
        return fpe.fixedNudge(neg, 1, 0, false, rounding, ctxnull);
    }
    if (zg >= 13) { // g below 2^-12: t = pi g = T 2^(2 - zg), T = (pi/4) G in [0.39, 0.79)
        var gw: FixedThreeWords = undefined;
        fx.wordsShiftRight(&gw, 3, o, no, bits - 192); // G's 192 bits, low by below 1
        const t = fixedMultiply(tt.TRIG_PI_OVER_4, gw);
        var t2: FixedThreeWords = undefined;
        const t_t = fixedSquare(t); // t^2 = t_t 2^(4 - 2 zg), 2 zg - 4 at least 22
        fx.wordsShiftRight(&t2, 3, &t_t, 3, 2 * zg - 4);
        sinVersSeries(t2, &p, &q);
        sn = fixedSubtract(t, fixedMultiply(t, fixedMultiply(t2, p)));
        vs = fixedMultiply(t2, q);
        zs = zg - 2;
    } else {
        // g = j/1024 + h, h below 2^-10, and s = pi h below 2^-8.3
        var f: [4]u64 = undefined;
        fx.wordsShiftRight(&f, 4, o, no, sh - 256); // g's 256 fraction bits
        const j: usize = @intCast(f[3] >> 54);
        const h: FixedThreeWords = .{ f[1], f[2], f[3] & ((@as(u64, 1) << 54) - 1) };
        const s = fixedMultiply(tt.TRIG_PI_OVER_4, fixedShiftLeft2(h));
        const s2 = fixedSquare(s);
        sinVersSeries(s2, &p, &q);
        sn = fixedSubtract(s, fixedMultiply(s, fixedMultiply(s2, p)));
        vs = fixedMultiply(s2, q);
        rotate(tt.TRIG_SIN[j], tt.TRIG_VERS[j], &sn, &vs);
        zs = 0;
    }
    // Error. Table: g's 192 bits are low by below 1 last bit (2^-192), so s is by below 1 + pi/4
    // + 1; the series are low by below 4; the rotation adds 0.5 for each table value and below 1
    // for each product: sin and vers are within 16 last bits, 2^-188, and sin is at least
    // sin(pi 2^-12), above 2^-10.4: within 2^-177.6 of it. Series: T is within 3 of its last bits
    // and T at least 0.39, so sin is within 2^-188 of it, vers within 2^-190. cos = 1 - vers is
    // at least cos(pi/4), above 2^-0.6: within 2^-187.4 of it. The reciprocals are low by below 4
    // last bits of 1/2 and the products by 1: tan and cot are within 2^-177.4 of them.
    // Windows: R - 114, R being 177 or 187. An error of g below 2^-rel of it adds below 2^(1 - rel)
    // to each result (sin pi g, cos pi g, tan pi g and cot pi g change by at most 1.6 times as much
    // as g, relatively, for g in (0, 1/4]): the windows are at most rel - 116.
    const cap = rel - 116;
    if (cap < 20) return null;
    // 1 - vers; for a g below about 2^-96 vers is 0 in 192 bits, and 1 - 2^-192 stands for 1
    const c: FixedThreeWords = if ((vs[0] | vs[1] | vs[2]) == 0) ALL_ONES else fixedSubtract(ZERO, vs);
    switch (fun) {
        .TRIG_PI_FUNCTION_SIN => return roundWords(sn, 192 + zs, 0, if (cap < 62) cap else 62, neg, rounding, ctxnull),
        .TRIG_PI_FUNCTION_COS => return roundWords(c, 192, 0, if (cap < 72) cap else 72, neg, rounding, ctxnull),
        .TRIG_PI_FUNCTION_TAN => { // sin / cos = 2 sin (1/(2 cos))
            return roundWords(fixedMultiply(sn, halfReciprocal(c)), 191 + zs, 0, if (cap < 62) cap else 62, neg, rounding, ctxnull);
        },
        .TRIG_PI_FUNCTION_COT => { // cos / sin, sin normalized to [1/2, 1) by z
            const z = 64 - ft.bitLen_u64(sn[2]);
            return roundWords(fixedMultiply(c, halfReciprocal(fixedShiftLeft(sn, z))), 191 - z - zs, 0, if (cap < 62) cap else 62, neg, rounding, ctxnull);
        },
    }
}

/// c mod 10^k, and whether c / 10^k, rounded down, is odd: k from 1 to 34, c below 10^34.
pub fn fixedFractionOfTen(c: u128, k: i64, odd: *bool) u128 {
    const t = ft.p10lo(if (k < 19) k else 19);
    const qr = fx.unsignedDividePow10(c, if (k < 19) k else 19);
    const q = qr.q;
    const r = qr.r;
    if (k <= 19) {
        odd.* = (low64(q) & 1) != 0;
        return r;
    }
    const qr2 = dpw.udiv128_pow10(0, low64(q), k - 19); // q is below 10^15
    odd.* = (qr2.q & 1) != 0;
    return fx.product(qr2.r, t) +% r;
}

// Ten-word numbers, least significant word first.
inline fn tenWordsShiftLeft1(r: *[10]u64, a: *const [10]u64) void {
    var i: usize = 9;
    while (i > 0) : (i -= 1) r[i] = (a[i] << 1) | (a[i - 1] >> 63);
    r[0] = a[0] << 1;
}

inline fn tenWordsLess(a: *const [10]u64, b: *const [10]u64) bool {
    var i: usize = 10;
    while (i > 0) {
        i -= 1;
        if (a[i] != b[i]) return a[i] < b[i];
    }
    return false;
}

inline fn tenWordsSubtract(r: *[10]u64, a: *const [10]u64, b: *const [10]u64) void {
    var borrow: u64 = 0;
    for (0..10) |i| {
        const s = ft.sub64(a[i], b[i], borrow);
        r[i] = s.v;
        borrow = s.c;
    }
}

/// fn of pi g for g = G / (2^(512 + a) 10^k), G of ten words, whose error is below 2^(128 + a)
/// of its last places: G scaled by 10^-k as wordsDecimal does (fixed_point_exp_log.zig), its
/// relative error then 2^-250 more.
fn trigPiOfFraction(fun: TrigPiFunction, neg: bool, g: *const [10]u64, a: i64, k: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    var top: isize = 9;
    while ((top >= 0) and (g[@intCast(top)] == 0)) top -= 1;
    if (top < 0) return null;
    const bits: i64 = 64 * @as(i64, top) + ft.bitLen_u64(g[@intCast(top)]);
    if (bits < 256) return null; // too near a multiple of pi/2 for 192 bits
    var rel = bits - 1 - 128 - a;
    if (rel > 250) rel = 250;
    var a4: [4]u64 = undefined;
    var o: [9]u64 = undefined;
    fx.wordsShiftRight(&a4, 4, g, 10, bits - 256); // the top 256 bits, low by below 2^-255 of them
    if (k == 0) return trigPiOfWords(fun, neg, &a4, 4, 768 + a - bits, rel, rounding, ctxnull);
    const j: usize = @intCast((15 + k) >> 4);
    const m = [1]u64{ft.p10lo(16 * @as(i64, @intCast(j)) - k)};
    var t5: [5]u64 = undefined;
    fx.wordsMultiply(&t5, &a4, 4, &m, 1);
    fx.wordsMultiply(&o, &t5, 5, &tables.FIXED_P10[j], 4);
    return trigPiOfWords(fun, neg, &o, 9, @as(i64, tables.FIXED_P10_SHIFT[j]) + 768 + a - bits, rel, rounding, ctxnull);
}

/// sin, cos or tan of x = (-1)^xneg c 10^q, |x| at least 10^-20 and, for q above 0, c 10^q
/// below 2^128: |x| / pi with 512 bits of 1/pi, its integer part split off exactly and its
/// fraction folded as fixedPointTrigPi's caller does, then the same kernels. The bits a
/// fraction loses near a multiple of pi/2 narrow the rounding window, so that a result it
/// cannot decide goes to the base-2 float kernel (base2FloatTrig).
pub fn fixedPointTrig(fun: TrigFunction, xneg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    // |x| / pi = c 10^q / pi = y / (2^512 10^k): y low by below X 2^-512 of a unit, below 2^128
    // last places.
    var x = c;
    var i = q;
    while (i > 0) : (i -= 19) {
        const t = ft.p10lo(if (i < 19) i else 19);
        x = fx.product(low64(x), t) +% (@as(u128, high64(x) *% t) << 64);
    }
    const k: i64 = if (q < 0) -q else 0;
    var y: [10]u64 = undefined;
    const xw = [2]u64{ low64(x), high64(x) };
    fx.wordsMultiply(&y, &tt.TRIG_INV_PI, 8, &xw, 2);
    if (k > 34) { // |x| below 1/10: g = |x| / pi
        const kn: TrigPiFunction = if (fun == .TRIG_FUNCTION_SIN) .TRIG_PI_FUNCTION_SIN else if (fun == .TRIG_FUNCTION_COS) .TRIG_PI_FUNCTION_COS else .TRIG_PI_FUNCTION_TAN;
        return trigPiOfFraction(kn, if (fun == .TRIG_FUNCTION_COS) false else xneg, &y, 0, k, rounding, ctxnull);
    }
    // |x| / pi = m + N / D, D = 10^k 2^512, m odd or even: the integer part of y, below 2^112,
    // split exactly by 10^k
    var odd: bool = undefined;
    const yi = fx.wordsToUnsigned128(y[9], y[8]);
    var ri: u128 = 0;
    if (k == 0) {
        odd = (y[8] & 1) != 0;
    } else {
        ri = fixedFractionOfTen(yi, k, &odd);
    }
    const ten = fx.fixedTen(k);
    var n = [10]u64{ y[0], y[1], y[2], y[3], y[4], y[5], y[6], y[7], low64(ri), high64(ri) };
    const dd = [10]u64{ 0, 0, 0, 0, 0, 0, 0, 0, low64(ten), high64(ten) };
    var n2: [10]u64 = undefined;
    var n4: [10]u64 = undefined;
    var g: [10]u64 = undefined;
    // sin pi (m + f) = (-1)^m sin pi f, cos likewise; tan has the period 1
    var neg = if (fun == .TRIG_FUNCTION_SIN) (xneg != odd) else if (fun == .TRIG_FUNCTION_COS) odd else xneg;
    tenWordsShiftLeft1(&n2, &n);
    if (tenWordsLess(&dd, &n2)) { // f above 1/2: sin pi (1 - f) = sin pi f, cos and tan change sign
        tenWordsSubtract(&n, &dd, &n);
        tenWordsShiftLeft1(&n2, &n);
        if (fun != .TRIG_FUNCTION_SIN) neg = !neg;
    }
    tenWordsShiftLeft1(&n4, &n2);
    const near = !tenWordsLess(&dd, &n4); // f at most 1/4
    const kn: TrigPiFunction = switch (fun) {
        .TRIG_FUNCTION_SIN => if (near) .TRIG_PI_FUNCTION_SIN else .TRIG_PI_FUNCTION_COS,
        .TRIG_FUNCTION_COS => if (near) .TRIG_PI_FUNCTION_COS else .TRIG_PI_FUNCTION_SIN,
        .TRIG_FUNCTION_TAN => if (near) .TRIG_PI_FUNCTION_TAN else .TRIG_PI_FUNCTION_COT,
    };
    if (near) return trigPiOfFraction(kn, neg, &n, 0, k, rounding, ctxnull);
    tenWordsSubtract(&g, &dd, &n2); // 1/2 - f, times 2
    return trigPiOfFraction(kn, neg, &g, 1, k, rounding, ctxnull);
}

/// The same for |x| from 10^-20 to below 10^-3, in a 4-word binary floating point and a window
/// of 130 bits, for the short x whose series' first terms are exact in 34 digits and so leave
/// the result too near a rounding boundary for fixedPointTrig.
pub fn fixedPointTrigNearZero(fun: TrigFunction, xneg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    // The series in x itself, each 4-word step within 2^-252 of it: R above 244, so the window
    // can be 130, as for the hyperbolic functions near 0. It must be that wide for a short x,
    // whose first terms can be exact in 34 digits: cos 1E-15 = 1 - 5E-31 + 4.2E-62.
    const x = Base2Float.pow10(Base2Float.of128(c), q);
    const x2 = Base2Float.sqr(x);
    const v = switch (fun) {
        .TRIG_FUNCTION_SIN => Base2Float.mul(x, sinOverT(x2)),
        .TRIG_FUNCTION_COS => cosSeries(x2),
        .TRIG_FUNCTION_TAN => Base2Float.div(Base2Float.mul(x, sinOverT(x2)), cosSeries(x2)),
    };
    return roundValue(v, 0, 130, if (fun == .TRIG_FUNCTION_COS) false else xneg, rounding, ctxnull);
}

// MARK: - The inverse functions: the angle of a point (x, y), from atan((2j + 1)/128) and one division.

// The terms of the arctangent series: for r below 2^-6.9 (the table's steps), 14 leave out below
// r^31/31 < 2^-216 of r; for t below 2^-11 (the small arguments), 9 leave out below t^20 < 2^-220.
const ATAN_TABLE_TERMS: usize = 14;
const ATAN_SMALL_TERMS: usize = 9;

/// atan r = r - r r^2 (1/3 - r^2/5 + ...), from r and r^2, low by below 4 last bits.
fn atanSeries(r: FixedThreeWords, r2: FixedThreeWords, terms: usize) FixedThreeWords {
    var p: FixedThreeWords = tt.TRIG_ODD_INV[terms];
    var k: usize = terms - 1;
    while (k >= 1) : (k -= 1) p = fixedSubtract(tt.TRIG_ODD_INV[k], fixedMultiply(r2, p));
    return fixedSubtract(r, fixedMultiply(r, fixedMultiply(r2, p)));
}

/// c 10^q, c nonzero and q from -80 to 76, as m 2^(e - 192), m's top bit set: within 2^-189 of
/// it.
fn decimalToBinary(c: u128, q: i64, m: *FixedThreeWords, e: *i64) void {
    if (q < 0) { // c 10^q = p / 2^sh, p at least 2^255 (c at least 1, 10^q's words normalized)
        var p: [7]u64 = undefined;
        const sh = fx.wordsDecimal(&p, c, q);
        var top: usize = 6;
        while (p[top] == 0) top -= 1;
        const bits: i64 = 64 * @as(i64, @intCast(top)) + ft.bitLen_u64(p[top]);
        fx.wordsShiftRight(m, 3, &p, 7, bits - 192);
        e.* = bits - sh;
        return;
    }
    if ((q == 0) and (high64(c) == 0) and (low64(c) == 1)) { // 1, as atan's x
        m.* = .{ 0, 0, @as(u64, 1) << 63 };
        e.* = 1;
        return;
    }
    var w = [_]u64{0} ** 9; // the value is w / 2^192: three zero words, then c 10^q
    var t = fx.fixedTen(if (q < 38) q else 38);
    const cw = [2]u64{ low64(c), high64(c) };
    var tw = [2]u64{ low64(t), high64(t) };
    fx.wordsMultiply(@as([*]u64, &w) + 3, &cw, 2, &tw, 2);
    if (q > 38) {
        const u = [4]u64{ w[3], w[4], w[5], w[6] };
        t = fx.fixedTen(q - 38);
        tw[0] = low64(t);
        tw[1] = high64(t);
        fx.wordsMultiply(@as([*]u64, &w) + 3, &u, 4, &tw, 2);
    }
    var top: usize = 8;
    while (w[top] == 0) top -= 1;
    const bits: i64 = 64 * @as(i64, @intCast(top)) + ft.bitLen_u64(w[top]);
    fx.wordsShiftRight(m, 3, &w, 9, bits - 192);
    e.* = bits - 192;
}

/// atan(y/x) for y/x from 2^-12 to 1 (and a little beyond, from a rounded y or x), x in
/// [1/4, 1/2) and y at most x, in 192 fraction bits: j from the doubles of y/x, c = (2j + 1)/128
/// and atan(y/x) = atan c + atan r, r = (y - c x)/(x + c y), |r| at most 1/128 and a little.
fn atanOfTable(y: FixedThreeWords, x: FixedThreeWords) FixedThreeWords {
    const t: f64 = (@as(f64, @floatFromInt(y[2])) + @as(f64, @floatFromInt(y[1])) * 0x1p-64) /
        (@as(f64, @floatFromInt(x[2])) + @as(f64, @floatFromInt(x[1])) * 0x1p-64);
    var j: u32 = @intFromFloat(t * 64);
    if (j > 63) j = 63;
    const c: FixedThreeWords = .{ 0, 0, @as(u64, 2 * j + 1) << 57 };
    var num = fixedSubtract(y, fixedMultiply(c, x));
    const below = (num[2] >> 63) != 0; // y/x below c
    if (below) num = fixedSubtract(ZERO, num);
    var den = add(x, fixedMultiply(c, y)); // in [1/4, 1)
    var s: i64 = 1;
    if ((den[2] >> 63) == 0) {
        den = fixedShiftLeft1(den);
        s = 2;
    }
    const r = fixedShiftLeft(fixedMultiply(num, halfReciprocal(den)), s);
    const a = atanSeries(r, fixedSquare(r), ATAN_TABLE_TERMS);
    return if (below) fixedSubtract(tt.TRIG_ATAN_MID[j], a) else add(tt.TRIG_ATAN_MID[j], a);
}

/// The angle of the point (x, y) or, if left, (-x, y), x = xm 2^(ex - 192) and
/// y = ym 2^(ey - 192) above 0, xm and ym with their top bits set, each within 2^-186 of it; in
/// radians, or divided by pi if pi; times 10^e10, with the sign neg, rounded.
fn angleRound(pi: bool, neg: bool, left: bool, ym_in: FixedThreeWords, ey_in: i64, xm_in: FixedThreeWords, ex_in: i64, e10: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    var ym = ym_in;
    var ey = ey_in;
    var xm = xm_in;
    var ex = ex_in;
    const swap = (ey > ex) or ((ey == ex) and ((ym[2] > xm[2]) or ((ym[2] == xm[2]) and ((ym[1] > xm[1]) or
        ((ym[1] == xm[1]) and (ym[0] > xm[0]))))));
    if (swap) { // the angle is pi/2 less atan(x/y)
        const tm = ym;
        ym = xm;
        xm = tm;
        const te = ey;
        ey = ex;
        ex = te;
    }
    const dlt = ey - ex; // y/x below 2^(dlt + 1)
    var zt: i64 = undefined;
    var phi: FixedThreeWords = undefined; // atan(y/x) = phi 2^-(192 + zt)
    if (dlt <= -12) { // below 2^-11: the series alone, on y/x normalized
        var t = fixedMultiply(ym, halfReciprocal(xm)); // ym / (2 xm) in (1/4, 1)
        const s: i64 = if ((t[2] >> 63) != 0) 0 else 1;
        t = fixedShiftLeft(t, s);
        zt = s - dlt - 1; // y/x = t 2^-zt, zt at least 11
        phi = atanSeries(t, fixedShiftRight(fixedSquare(t), 2 * zt), ATAN_SMALL_TERMS);
    } else {
        phi = atanOfTable(fixedShiftRight(ym, 1 - dlt), fixedShiftRight(xm, 1));
        zt = 0;
    }
    var v: FixedThreeWords = undefined;
    var sh: i64 = undefined;
    if (!swap and !left) {
        v = phi;
        sh = 192 + zt;
    } else { // 190 fraction bits: TRIG_PI_OVER_4 is pi in them
        const pi190: FixedThreeWords = tt.TRIG_PI_OVER_4;
        const p = fixedShiftRight(phi, zt + 2);
        v = if (swap) fixedSubtract(fixedShiftRight(pi190, 1), p) else p;
        if (left) v = fixedSubtract(pi190, v);
        sh = 190;
    }
    if (pi) v = fixedMultiply(v, tt.TRIG_INV_PI[5..8].*); // 1/pi in 192 bits, low by below 1
    // Error. y/x is within 2^-185 of it (each part within 2^-186), and atan changes relatively
    // less than its argument; the series and the reductions add below 8 last bits of 2^-192 and
    // of the table value, and phi is at least atan 2^-12 on the table: phi is within 2^-172.9 of
    // it. After a subtraction from pi/2 or pi, at least pi/4, below 2^-185; the product by 1/pi
    // adds 2^-189: R is at least 172, and the window, R - 114, 56 leaves a margin.
    return roundWords(v, sh, e10, 56, neg, rounding, ctxnull);
}

/// The angle of the point (xc, yc 10^q) or, if left, (-xc, yc 10^q), yc and xc nonzero, in
/// radians or, if pi, in half-revolutions, times 10^e10, with the sign neg. q from -73 to 73.
pub fn fixedPointAngle(pi: bool, neg: bool, left: bool, yc: u128, xc: u128, q: i64, e10: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    var ym: FixedThreeWords = undefined;
    var xm: FixedThreeWords = undefined;
    var ey: i64 = undefined;
    var ex: i64 = undefined;
    decimalToBinary(yc, q, &ym, &ey);
    decimalToBinary(xc, 0, &xm, &ex);
    return angleRound(pi, neg, left, ym, ey, xm, ex, e10, rounding, ctxnull);
}

/// 1/(2 sqrt v) for v in [1/4, 1), in (1/2, 1]: two Newton steps from a double, 53 -> 106 ->
/// 212 bits, s += 2 s (1/4 - v s^2). Within 4 last bits.
fn halfRootReciprocal(v: FixedThreeWords) FixedThreeWords {
    const y: f64 = 0.5 / @sqrt(@as(f64, @floatFromInt(v[2])) * 0x1p-64 + @as(f64, @floatFromInt(v[1])) * 0x1p-128);
    var s: FixedThreeWords = .{ 0, 0, if (y >= 1) ~@as(u64, 0) else @as(u64, @intFromFloat(y * 0x1p64)) };
    const quarter: FixedThreeWords = .{ 0, 0, @as(u64, 1) << 62 };
    for (0..2) |_| {
        const e = fixedSubtract(fixedMultiply(v, fixedSquare(s)), quarter); // v s^2 - 1/4, small
        if ((e[2] >> 63) != 0) {
            s = add(s, fixedShiftLeft1(fixedMultiply(s, fixedSubtract(ZERO, e))));
        } else {
            s = fixedSubtract(s, fixedShiftLeft1(fixedMultiply(s, e)));
        }
    }
    return s;
}

/// asin (or acos, if acos) of a = (-1)^neg c 10^q, |a| from 10^-74 to below 1, in radians or,
/// if pi, in half-revolutions.
pub fn fixedPointArcSinCos(acos: bool, pi: bool, neg: bool, c: u128, q: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    var am: FixedThreeWords = undefined;
    var vm: FixedThreeWords = undefined;
    var ea: i64 = undefined;
    var ev: i64 = undefined;
    decimalToBinary(c, q, &am, &ea);
    // 1 - a^2 = vm 2^(ev - 192)
    if (q + ft.digitLen_u128(low64(c), high64(c)) == 0) { // a from 1/10 to 1: (1 - a)(1 + a), 1 - a exact
        const one = fx.fixedTen(-q);
        var um: FixedThreeWords = undefined;
        var wm: FixedThreeWords = undefined;
        var eu: i64 = undefined;
        var ew: i64 = undefined;
        decimalToBinary(one -% c, q, &um, &eu);
        decimalToBinary(one +% c, q, &wm, &ew);
        vm = fixedMultiply(um, wm);
        ev = eu + ew;
        if ((vm[2] >> 63) == 0) {
            vm = fixedShiftLeft1(vm);
            ev -= 1;
        }
    } else { // a below 1/10, a^2 below 1/100; for an a below about 2^-96, a^2 is 0 in 192 bits,
        // and 1 - 2^-192 stands for 1
        const a2 = fixedShiftRight(fixedSquare(am), -2 * ea);
        vm = if ((a2[0] | a2[1] | a2[2]) == 0) ALL_ONES else fixedSubtract(ZERO, a2);
        ev = 0;
    }
    // its root, rm 2^(er - 192): v in [1/4, 1) times 2^(an even power)
    if ((ev & 1) != 0) {
        vm = fixedShiftRight(vm, 1);
        ev += 1;
    }
    var rm = fixedShiftLeft1(fixedMultiply(vm, halfRootReciprocal(vm))); // 2 v / (2 sqrt v), in [1/2, 1)
    var er = @divTrunc(ev, 2);
    if ((rm[2] >> 63) == 0) { // only for a v of 1/4 less its last bits
        rm = fixedShiftLeft1(rm);
        er -= 1;
    }
    // asin a = atan2(a, root), acos a = atan2(root, a)
    if (acos) return angleRound(pi, false, neg, rm, er, am, ea, 0, rounding, ctxnull);
    return angleRound(pi, neg, false, am, ea, rm, er, 0, rounding, ctxnull);
}

/// asin (if asin) or atan of t = (yc / xc) 10^q, |t| from 10^-41 to below 10^-3, with the sign
/// neg, in a 4-word binary floating point and a window of 130 bits, for the short t that leave
/// the result too near a rounding boundary for fixedPointAngle and fixedPointArcSinCos.
pub fn fixedPointArcNearZero(asin: bool, neg: bool, yc: u128, xc: u128, q: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    // As fixedPointTrigNearZero: the series in t = y/x itself, for a short t whose first terms
    // can be exact in 34 digits (asin 6E-16 = 6E-16 + 3.6E-47 + ...). t below 10^-3: 13 terms
    // leave out below t^28 < 2^-279 of it; each 4-word step is within 2^-252, so R is above 244
    // and the window 130.
    const t = Base2Float.div(Base2Float.pow10(Base2Float.of128(yc), q), Base2Float.of128(xc));
    const t2 = Base2Float.sqr(t);
    const one = Base2Float.of(1);
    var s: Base2Float = undefined;
    if (asin) { // asin t = t (1 + t^2/6 (1 + 9 t^2/20 (1 + ...))), the ratios (2k - 1)^2 / (2k (2k + 1))
        s = one;
        var k: u64 = 13;
        while (k >= 1) : (k -= 1) s = Base2Float.add(one, Base2Float.divw(Base2Float.mulw(Base2Float.mul(t2, s), (2 * k - 1) * (2 * k - 1)), (2 * k) * (2 * k + 1)));
    } else { // atan t = t (1 - t^2/3 + t^4/5 - ...)
        s = Base2Float.divw(one, 27);
        var k: u64 = 12;
        while (true) : (k -= 1) {
            s = Base2Float.sub(Base2Float.divw(one, 2 * k + 1), Base2Float.mul(t2, s));
            if (k == 0) break;
        }
    }
    return roundValue(Base2Float.mul(t, s), 0, 130, neg, rounding, ctxnull);
}
