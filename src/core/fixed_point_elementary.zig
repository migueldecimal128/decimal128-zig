// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! exp, exp2, exp10, e^x - 1, 2^x - 1, 10^x - 1, ln, log2, log10 and ln(1 + x) in its three
//! bases in fixed point, decimal128-c-libbid's method (src/bid128_exp.c and src/bid128_log.c): e^x as
//! 10^k e^r with e^r from tables and a short series in 192 bits, ln x as k ln 10 + e ln 2 +
//! ln(1 + v) from tables and a short series in 256 bits. The error is far below a unit in
//! the last place, so it decides the rounding of nearly every result.
//!
//! Each returns the correctly rounded result, with its flags (inexact) in ctxnull, when the
//! fixed-point value decides the rounding. It returns null, with no flags, when it does
//! not: an exact result (which takes the preferred exponent), one within the error of half
//! way between two decimal128 values, or an input outside the range it covers (near the
//! ends of the exponent range, or so near 0 or 1 that the result is a short number nudged).
//! The caller then computes the result in multiple precision
//! (multi_precision_elementary.zig), as before.
//!
//! Ported from decimal128-c (core/src/FixedPointElementary.c and
//! core/include/FixedPointElementary.h), which ported it from decimal128-c-libbid 4003c4c:
//! d128bid_exp, d128bid_exp10, d128bid_expm1 and expm1Near0 (src/bid128_exp.c); logAny,
//! logNear1, firstDigit, d128bid_log1p, divideByLn2 and divideByLn10 (src/bid128_log.c);
//! d128bid_fixed_decimal and d128bid_fixed_round (src/bid_fixed.c). Where c-libbid goes on
//! to its 512-bit series or its wide path, or nudges a short number, these return null and
//! the caller's multiple-precision path decides, except that the log of 1 + x nudges a tiny
//! x as d128bid_log1p does (d128bid_nudge, src/bid_wide.c). 2^x is d128bid_exp2
//! (src/bid128_exp.c, 7180e91) without its whole numbers, which the caller takes. 2^x - 1,
//! 10^x - 1 and the logs of 1 + x in bases 2 and 10, which c-libbid does not have, are its
//! e^x - 1 on x ln 2 and x ln 10 and its ln(1 + x) divided as its log2 and log10 divide ln x.
//!
//! In Zig: C's unsigned arithmetic wraps (+%, -%, *%) wherever C's does, and mixed shift,
//! bitwise and arithmetic expressions are parenthesized as C groups them.

const d = @import("d128.zig");
const D128 = d.D128;
const Context = @import("context.zig").Context;
const Round = @import("round.zig").Round;
const finalize = @import("finalize.zig");
const residue = @import("../primitive/residue.zig");
const U128 = @import("../primitive/u128.zig").U128;
const ft = @import("finalize_tte.zig"); // p10lo, p10hi, pow10_4, bitLen_u64, digitLen_u128, add64, sub64
const fx = @import("fixed_point_exp_log.zig");
const mpe = @import("multi_precision_elementary.zig"); // powerOfTen128
const tables = @import("../primitive/elementary_tables.zig");

const Fixed192 = fx.Fixed192;
const low64 = fx.low64;
const high64 = fx.high64;
const pack_128_64x64 = fx.pack_128_64x64;

/// The bases of the logarithms. They are the values d128_logp1_expm1.zig's LOGP1_BASE_*
/// use.
pub const FIXED_POINT_BASE_E: i64 = 0;
pub const FIXED_POINT_BASE_2: i64 = 2;
pub const FIXED_POINT_BASE_10: i64 = 10;

// MARK: - Rounding

pub const FixedDecimal = struct { z: u128, aboveHalf: bool };

/// m / 2^sh (m has n words, at most 9, sh at least 192) as its 34 digits
/// z * 10^(guess - 33), guess being the power of ten of the first digit, tried and
/// corrected up to three times, and whether the fraction after z is above a half. null
/// when the fraction is within 2^-window (window at most 256) of 0 or of a half, so that an
/// error below that might change the rounding (C's fixedDecimal).
pub inline fn fixedDecimal(m: [*]const u64, n: usize, sh: i64, guess: *i64, window: i64) ?FixedDecimal {
    var dg = guess.*;
    var p = [_]u64{0} ** 14;
    var o: [7]u64 = undefined; // 256 fraction bits, then 192 integer bits
    var z: u128 = undefined;
    var tries: i64 = 0;
    while (true) : (tries += 1) {
        if ((tries == 4) or (dg > 33) or (dg < -42)) return null;
        const t = ft.pow10_4(33 - dg);
        fx.mul_u64Array(@as([*]u64, &p) + 1, m, n, &t, 4); // and 64 more fraction bits, so that sh + 64 >= 256
        fx.shr_u64Array(&o, 7, &p, n + 5, sh - 192);
        z = pack_128_64x64(o[5], o[4]);
        if ((o[6] != 0) or (z >= mpe.powerOfTen128(34))) {
            dg += 1;
        } else if (z < mpe.powerOfTen128(33)) {
            dg -= 1;
        } else {
            break;
        }
    }
    // The fraction is within the window of 0, a half or 1 when its bits after the first, up
    // to the window, are all equal.
    const f = [4]u64{ o[0] << 1, (o[1] << 1) | (o[0] >> 63), (o[2] << 1) | (o[1] >> 63), (o[3] << 1) | (o[2] >> 63) };
    const ones = ~@as(u64, 0);
    var all0: u64 = 0;
    var all1: u64 = ones;
    var left = window - 1;
    var i: usize = 3;
    while (left > 0) : ({
        left -= 64;
        i -%= 1;
    }) {
        const mask: u64 = if (left >= 64) ones else ~(ones >> @as(u6, @intCast(left)));
        all0 |= (f[i] & mask);
        all1 &= (f[i] | ~mask);
    }
    if ((all0 == 0) or (all1 == ones)) return null;
    guess.* = dg;
    return .{ .z = z, .aboveHalf = (o[3] >> 63) != 0 };
}

/// z * 10^e10 and a fraction after it that is neither 0 nor a half, rounded (C's
/// roundFixed).
pub inline fn roundFixed(neg: bool, z: u128, aboveHalf: bool, e10: i64, rounding: Round, ctxnull: ?*Context) D128 {
    return finalize.finalize_128_ctxnull(neg, e10, U128{ .v = z }, if (aboveHalf) residue.RESIDUE_GT_HALF else residue.RESIDUE_LT_HALF, rounding, ctxnull);
}

/// A result very slightly above (or, when !above, below) c * 10^q in magnitude, c nonzero,
/// by less than a tenth of a unit in the 34th digit, rounded (inexact): for an f(x) that
/// differs from x, or from 1, by far less than that. d128bid_nudge (decimal128-c-libbid
/// src/bid_wide.c) (C's fixedNudge).
pub inline fn fixedNudge(neg: bool, c_in: u128, q_in: i64, above: bool, rounding: Round, ctxnull: ?*Context) D128 {
    var c = c_in;
    const pad = 34 - ft.digitLen_u128(low64(c), high64(c));
    var k = pad;
    while (k > 0) : (k -= 19) { // c * 10^pad < 10^34, so no step overflows
        c *= ft.p10lo(if (k < 19) k else 19);
    }
    var q = q_in - pad;
    if (above) return roundFixed(neg, c, false, q, rounding, ctxnull);
    // 10^33 less a little is 10^34 - 1 tenths and a little
    if (c == mpe.powerOfTen128(33)) {
        c = mpe.powerOfTen128(34);
        q -= 1;
    }
    return roundFixed(neg, c - 1, true, q, rounding, ctxnull);
}

/// fixedDecimal, then rounded (C's fixedRound).
inline fn fixedRound(m: [*]const u64, n: usize, sh: i64, guess_in: i64, neg: bool, window: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    var guess = guess_in;
    const r = fixedDecimal(m, n, sh, &guess, window) orelse return null;
    return roundFixed(neg, r.z, r.aboveHalf, guess - 33, rounding, ctxnull);
}

/// The sign, the coefficient, the exponent and the power of ten of the first digit of a
/// finite x (C's FixedOperand).
const FixedOperand = struct { neg: bool, c: u128, q: i64, sci: i64 };

inline fn fixedOperand(x: D128) FixedOperand {
    const c: u128 = d.d128_u128(x).v;
    const q = d.d128_qExp(x);
    return .{
        .neg = d.d128_signFlag(x),
        .c = c,
        .q = q,
        .sci = q + ft.digitLen_u128(low64(c), high64(c)) - 1,
    };
}

// MARK: - exp and exp10

/// Whether c * 10^q, at least 1 and below 10^4, is a whole number, and the number when it
/// is (C's wholeNumber).
inline fn wholeNumber(c_in: u128, q: i64) ?u64 {
    if (q >= 0) return low64(c_in) *% ft.p10lo(q);
    const low_bits: u6 = @intCast(if (-q < 31) -q else 31);
    if ((low64(c_in) & ((@as(u64, 1) << low_bits) - 1)) != 0) return null; // 2^-q divides c
    var c = c_in;
    var k = -q;
    while (k > 0) { // c / 10^-q, 19 digits at a time, while nothing is left over
        const step = if (k < 19) k else 19;
        const qr = fx.divPow10_q128r64_128(c, step);
        if (qr.r != 0) return null;
        c = qr.q;
        k -= step;
    }
    return low64(c);
}

/// e^x for a finite nonzero x.
pub fn fixedPointExp(x: D128, rounding: Round, ctxnull: ?*Context) ?D128 {
    const a = fixedOperand(x);
    if ((a.sci > 4) or (a.sci < -35)) return null;
    var o: [5]u64 = undefined;
    fx.ofDecimal_fixed64_256(&o, a.c, a.q);
    if (o[4] > 14200) return null;
    const r = fx.expFixed(&o, a.neg, 0, false, 74) orelse return null;
    return roundFixed(false, r.z, r.aboveHalf, r.e10, rounding, ctxnull);
}

/// 10^x for a finite nonzero x. A whole x gives its exact power of ten, with the preferred
/// exponent 0 (IEEE 754-2019 9.2.2) or as near to it as 34 digits allow.
pub fn fixedPointExp10(x: D128, rounding: Round, ctxnull: ?*Context) ?D128 {
    const a = fixedOperand(x);
    if ((a.sci > 3) or (a.sci < -35)) return null;
    // A whole x is the only exact one, and there is no half way.
    if (a.sci >= 0) {
        if (wholeNumber(a.c, a.q)) |w| {
            const n: i64 = if (a.neg) -@as(i64, @intCast(w)) else @intCast(w);
            if ((n < -6176) or (n > 6144)) return null;
            // The preferred exponent is 0 (IEEE 754-2019 9.2.2); this is as near as 34 digits
            // allow.
            const zeros: i64 = if (n <= 0) 0 else (if (n < 33) n else 33);
            return D128.from_sign_qexp_coeff(false, n - zeros, U128{ .v = mpe.powerOfTen128(zeros) });
        }
    }
    var o: [5]u64 = undefined;
    var p: [9]u64 = undefined;
    fx.ofDecimal_fixed64_256(&o, a.c, a.q);
    // x = n + the fraction, which is then at least 0
    var n: i64 = @intCast(o[4]);
    if (a.neg) {
        n = -n - @as(i64, @intFromBool((o[0] | o[1] | o[2] | o[3]) != 0));
        fx.neg_u64Array(&o, 4);
    }
    if ((n > 6144) or (n < -6144)) return null;
    // Times ln 10. The error is below 2^-240.
    fx.mul_u64Array(&p, &o, 4, &tables.FIXED_LN10, 4);
    var carry: u64 = 0;
    for (0..4) |i| { // FIXED_LN10 is ln 10 - 2
        const t = pack_128_64x64(o[i] >> 63, o[i] << 1) +% p[i + 4] +% carry;
        p[i + 4] = low64(t);
        carry = high64(t);
    }
    p[8] = carry;
    const r = fx.expFixed(p[4..9], false, n, false, 74) orelse return null;
    return roundFixed(false, r.z, r.aboveHalf, r.e10, rounding, ctxnull);
}

/// o = o ln 2, o having 256 fraction bits and an integer word. It is low by less than 2^-240.
inline fn timesLn2(o: *[5]u64) void {
    var p: [9]u64 = undefined;
    fx.mul_u64Array(&p, o, 5, &tables.FIXED_LN2, 4);
    for (0..5) |i| o[i] = p[i + 4];
}

/// 2^x for a finite nonzero x that is not a whole number (the caller takes those: 2^n is pown).
pub fn fixedPointExp2(x: D128, rounding: Round, ctxnull: ?*Context) ?D128 {
    const a = fixedOperand(x);
    if ((a.sci > 4) or (a.sci < -35)) return null;
    // |x| ln 2. It is low by less than 2^-240.
    var o: [5]u64 = undefined;
    fx.ofDecimal_fixed64_256(&o, a.c, a.q);
    timesLn2(&o);
    if (o[4] > 14200) return null;
    const r = fx.expFixed(&o, a.neg, 0, false, 74) orelse return null;
    return roundFixed(false, r.z, r.aboveHalf, r.e10, rounding, ctxnull);
}

// MARK: - e^x - 1, 2^x - 1 and 10^x - 1

/// o = o ln 10, o having 256 fraction bits and an integer word. It is low by less than
/// 2^-240.
inline fn timesLn10(o: *[5]u64) void {
    var p: [9]u64 = undefined;
    fx.mul_u64Array(&p, o, 5, &tables.FIXED_LN10, 4);
    var carry: u64 = 0;
    for (0..5) |i| { // FIXED_LN10 is ln 10 - 2; the integer word stays below 2^15
        const t = pack_128_64x64(o[i] >> 63, o[i] << 1) +% p[i + 4] +% carry;
        o[i] = low64(t);
        carry = high64(t);
    }
}

/// e^u - 1 for |u| = p / 2^sh below 2^-16 (p has n words, at most 12): the series, with
/// 192 bits kept after the leading zeros. The error is below 2^-187 of the result.
inline fn expMinusOneNear0(neg: bool, p: [*]const u64, n: usize, sh: i64, guess: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    var top: usize = n - 1;
    while (p[top] == 0) top -= 1;
    const cut = 64 * @as(i64, @intCast(top)) + ft.bitLen_u64(p[top]) - 192;
    var z: Fixed192 = undefined; // |u| = z / 2^(192 + g), and the same as a fraction
    var f: Fixed192 = undefined;
    fx.shr_u64Array(&z, 3, p, n, cut);
    const g = sh - cut - 192;
    fx.shr_u64Array(&f, 3, &z, 3, g);
    var h = fx.load_fixed192(&tables.FIXED_FACT[13]);
    var carry: u64 = 0;
    var k: usize = 12;
    while (k >= 2) : (k -= 1) {
        const t = fx.mul_fixed192(h, f);
        h = if (neg) fx.sub_fixed192(fx.load_fixed192(&tables.FIXED_FACT[k]), t) else fx.add_fixed192(fx.load_fixed192(&tables.FIXED_FACT[k]), t, &carry);
    }
    const t = fx.mul_fixed192(z, fx.mul_fixed192(f, h));
    carry = 0;
    const y = if (neg) fx.sub_fixed192(z, t) else fx.add_fixed192(z, t, &carry);
    const m = [4]u64{ y[0], y[1], y[2], carry };
    return fixedRound(&m, 4, 192 + g, guess, neg, 70, rounding, ctxnull);
}

/// base^x - 1, for base FIXED_POINT_BASE_E, _2 or _10, for a finite nonzero x.
pub fn fixedPointExpMinusOne(x: D128, base: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    const a = fixedOperand(x);
    if ((a.sci > @as(i64, if (base == FIXED_POINT_BASE_10) 3 else 4)) or (a.sci < -35)) return null;
    var o: [5]u64 = undefined;
    fx.ofDecimal_fixed64_256(&o, a.c, a.q);
    if (base == FIXED_POINT_BASE_10) timesLn10(&o);
    if (base == FIXED_POINT_BASE_2) timesLn2(&o);
    if ((o[4] == 0) and ((o[3] >> 48) == 0)) {
        // |u| below 2^-16, which makes x below 1, so q < 0: |x| = p / 2^sh exactly, and for
        // 2^x - 1 and 10^x - 1, |u| = |x| ln base = p (ln base) / 2^(sh + 256), FIXED_LN2 being
        // ln 2 and FIXED_LN10 ln 10 - 2.
        var p: [7]u64 = undefined;
        const sh = fx.ofDecimal_u64Array(&p, a.c, a.q);
        if (base == FIXED_POINT_BASE_E) return expMinusOneNear0(a.neg, &p, 7, sh, a.sci, rounding, ctxnull);
        var ln = [5]u64{ tables.FIXED_LN2[0], tables.FIXED_LN2[1], tables.FIXED_LN2[2], tables.FIXED_LN2[3], 0 };
        if (base == FIXED_POINT_BASE_10) {
            for (0..4) |i| ln[i] = tables.FIXED_LN10[i];
            ln[4] = 2;
        }
        var w: [12]u64 = undefined;
        fx.mul_u64Array(&w, &p, 7, &ln, 5);
        return expMinusOneNear0(a.neg, &w, 12, sh + 256, a.sci, rounding, ctxnull);
    }
    if (if (a.neg) (o[4] >= 85) else (o[4] >= 77)) {
        if (a.neg) { // e^-85 < 10^-36: -1 and less than a half unit above it
            return roundFixed(true, mpe.powerOfTen128(34) - 1, true, -34, rounding, ctxnull);
        }
        if (o[4] > 14200) return null;
        const r = fx.expFixed(&o, false, 0, true, 74) orelse return null;
        return roundFixed(false, r.z, r.aboveHalf, r.e10, rounding, ctxnull);
    }
    const core = fx.expCore(&o, a.neg) orelse return null;
    const y = core.y;
    const k = core.k;
    // |e^u - 1|, 192 fraction bits. The error is below 2^-185 (e^u), and |u| is at least
    // 2^-16, so that is below 2^-55 of a unit in the last place.
    var m = [_]u64{0} ** 6;
    var guess: i64 = undefined;
    if (k >= 0) {
        const ten = [2]u64{ ft.p10lo(k), ft.p10hi(k) };
        var w: [5]u64 = undefined;
        fx.mul_u64Array(&w, &y, 3, &ten, 2);
        for (0..6) |i| m[i] = (if (i < 5) (w[i] << 4) else 0) | (if (i > 0) (w[i - 1] >> 60) else 0);
        const whole = pack_128_64x64(m[4], m[3]) -% 1;
        m[3] = low64(whole);
        m[4] = high64(whole);
        guess = if (k > 0) k else (if (a.sci < 0) a.sci else 0);
    } else {
        const j = (15 - k) >> 4;
        const unit = [1]u64{ft.p10lo(16 * j + k)};
        var scaled: [4]u64 = undefined;
        var w: [8]u64 = undefined;
        fx.mul_u64Array(&scaled, &y, 3, &unit, 1);
        const ju: usize = @intCast(j);
        fx.mul_u64Array(&w, &scaled, 4, &tables.FIXED_P10[ju], 4);
        fx.shr_u64Array(&m, 3, &w, 8, 188 + @as(i64, tables.FIXED_P10_SHIFT[ju]) - 192);
        var b: u64 = 0;
        for (0..3) |i| {
            const s = ft.sub64(0, m[i], b);
            m[i] = s.v;
            b = s.c;
        }
        guess = if (a.sci < 0) a.sci else -1;
    }
    return fixedRound(&m, 6, 192, guess, a.neg, 55, rounding, ctxnull);
}

// MARK: - Logarithms

/// s = s / ln 2, half as large: 1 / ln 2 < 2, taken with 255 fraction bits
inline fn divideByLn2(s: *[4]u64) void {
    var p: [8]u64 = undefined;
    fx.mul_u64Array(&p, s, 4, tables.FIXED_INVLN2_511[4..8], 4);
    for (0..4) |i| s[i] = p[i + 4];
}

/// s = s / ln 10
inline fn divideByLn10(s: *[4]u64) void {
    var p: [8]u64 = undefined;
    fx.mul_u64Array(&p, s, 4, tables.FIXED_INVLN10_512[4..8], 4);
    for (0..4) |i| s[i] = p[i + 4];
}

/// s = s / ln base, for s with 192 fraction bits
inline fn divideByLnBase(s: *[4]u64, base: i64) void {
    if (base == FIXED_POINT_BASE_10) {
        divideByLn10(s);
    } else if (base == FIXED_POINT_BASE_2) {
        divideByLn2(s);
        s[3] = (s[3] << 1) | (s[2] >> 63); // and not half as large
        s[2] = (s[2] << 1) | (s[1] >> 63);
        s[1] = (s[1] << 1) | (s[0] >> 63);
        s[0] <<= 1;
    }
}

/// The power of ten of the first digit of s, which has 192 fraction bits; not below -6
inline fn firstDigit(s: *const [4]u64) i64 {
    var dg: i64 = if (s[3] >= 1000) 3 else if (s[3] >= 100) 2 else if (s[3] >= 10) 1 else 0;
    var t = s[2];
    while ((s[3] == 0) and (dg > -6)) { // after the point
        const u = fx.product(t, 10);
        dg -= 1;
        if (high64(u) != 0) break;
        t = low64(u);
    }
    return dg;
}

/// The log of 1 + dd * 10^q or, when neg, of 1 - dd * 10^q, both below 2^-16: the series,
/// with 192 bits kept after the leading zeros. The error is below 2^-187 of the result.
inline fn logNear1(base: i64, dd: u128, q: i64, neg: bool, rounding: Round, ctxnull: ?*Context) ?D128 {
    var m: [4]u64 = undefined;
    var shift = fx.lnNear1(dd, q, neg, &m);
    const guess = q + ft.digitLen_u128(low64(dd), high64(dd)) - 1;
    if (base == FIXED_POINT_BASE_2) {
        divideByLn2(&m);
        shift -= 1;
    } else if (base == FIXED_POINT_BASE_10) {
        divideByLn10(&m);
    }
    return fixedRound(&m, 4, shift, guess, neg, 70, rounding, ctxnull);
}

/// s, the log of x, rounded. Below 6 last bits of error, and 10 in base 2. |ln x| >= 2^-17
/// here, so that is below 2^-62 of a unit in the last place. In base 10 both are smaller by
/// ln 10, but for the last bit lost by the division.
inline fn roundLog(s: *[4]u64, base: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    const neg = @as(i64, @bitCast(s[3])) < 0;
    if (neg) fx.neg_u64Array(s, 4);
    divideByLnBase(s, base);
    return fixedRound(s, 4, 192, firstDigit(s), neg, 58, rounding, ctxnull);
}

/// The log of x in base FIXED_POINT_BASE_*, for a finite x above zero.
pub fn fixedPointLog(x: D128, base: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    const a = fixedOperand(x);
    if ((a.q <= 0) and (a.q >= -34)) {
        const one = mpe.powerOfTen128(-a.q);
        const below = a.c < one;
        const dd = if (below) one - a.c else a.c - one;
        if (dd == 0) return null; // x = 1
        if (dd < (one >> 16)) return logNear1(base, dd, a.q, below, rounding, ctxnull);
    }
    // x = 10^q 2^e (1 + v)
    const e: i64 = 127 - @as(i64, @clz(a.c));
    const cf: u128 = if (e == 0) 0 else a.c << @intCast(128 - e);
    var v = [3]u64{ 0, low64(cf), high64(cf) };
    var s = [4]u64{ 0, 0, 0, 0 };
    fx.addMultiple(&s, &tables.FIXED_LN10, 2, a.q);
    fx.addMultiple(&s, &tables.FIXED_LN2, 0, e);
    fx.lnCore(&v, &s);
    return roundLog(&s, base, rounding, ctxnull);
}

/// The log of 1 + x in base FIXED_POINT_BASE_*, for a finite nonzero x above -1.
pub fn fixedPointLogOnePlus(x: D128, base: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    const a = fixedOperand(x);
    if (a.sci < -35) { // ln(1 + x) is x - x^2 / 2: x nudged; in base 2 or 10 it is not
        if (base != FIXED_POINT_BASE_E) return null;
        return fixedNudge(a.neg, a.c, a.q, a.neg, rounding, ctxnull);
    }
    var q = a.q;
    var w = [7]u64{ low64(a.c), high64(a.c), 0, 0, 0, 0, 0 }; // 1 + x = w * 10^q, exactly
    if (q < -38) { // so |x| is below 10^-5
        return logNear1(base, a.c, q, a.neg, rounding, ctxnull);
    }
    if (q < 0) {
        var one = mpe.powerOfTen128(-q);
        if (a.c < (one >> 16)) return logNear1(base, a.c, q, a.neg, rounding, ctxnull);
        if (a.neg and !(a.c < one)) return null; // x <= -1: the caller's
        one = if (a.neg) one -% a.c else one +% a.c;
        w[0] = low64(one);
        w[1] = high64(one);
    } else if (a.neg) {
        return null; // x <= -1: the caller's
    } else if (a.sci < 57) { // and beyond that, 1 is too small to matter
        const t = ft.pow10_4(q);
        const cw = [2]u64{ low64(a.c), high64(a.c) };
        fx.mul_u64Array(&w, &cw, 2, &t, 4);
        var b: u64 = 1;
        for (0..3) |i| {
            const s = ft.add64(w[i], 0, b);
            w[i] = s.v;
            b = s.c;
        }
        q = 0;
    }
    // w = 2^e (1 + v), w below 2^192
    var top: usize = 2;
    while (w[top] == 0) top -= 1;
    const e = 64 * @as(i64, @intCast(top)) + ft.bitLen_u64(w[top]) - 1;
    var v: [3]u64 = undefined;
    const wide = [6]u64{ 0, 0, 0, w[0], w[1], w[2] };
    var s = [4]u64{ 0, 0, 0, 0 };
    fx.shr_u64Array(&v, 3, &wide, 6, e);
    fx.addMultiple(&s, &tables.FIXED_LN10, 2, q);
    fx.addMultiple(&s, &tables.FIXED_LN2, 0, e);
    fx.lnCore(&v, &s);
    return roundLog(&s, base, rounding, ctxnull); // the error is as for the log of x
}
