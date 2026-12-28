// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Fixed-point exp and ln, for pow (d128_pow_fixed_point.zig) and the elementary functions
//! (fixed_point_elementary.zig). Words are least significant first. Products keep the high
//! words and drop the rest, so each is low by less than one last bit. Ported from
//! decimal128-c (core/include/FixedPointExpLog.h), which copied them from
//! decimal128-c-libbid 7180e91 (src/bid_fixed.h and src/bid_explog.h); only expFixed
//! differs from there: it returns the digits, the exponent and whether the fraction is
//! above a half, which the caller rounds, instead of a BID value.
//! divideUnsigned128By64 and unitOverTen_fixed128 (C's u128_div64 and unitOverTen_fixed128) are
//! decimal128-c's own. Only what pow and the elementary functions use is here. The tables
//! are in elementary_tables.zig.
//!
//! In Zig: C's unsigned __int128 is u128, and the unsigned arithmetic wraps (+%, -%, *%)
//! wherever C's does. Mixed shift, bitwise and arithmetic expressions are parenthesized as
//! C groups them (Zig puts &, ^ and | at one level, above the comparisons).

const dpw = @import("../primitive/div_pow10_word_reciprocal.zig"); // udiv128_pow10, udiv128by64_pow10
const ft = @import("finalize_tte.zig"); // p10lo, p10hi, bitLen_u64, add64, sub64
const mpe = @import("multi_precision_elementary.zig"); // powerOfTen128
const tables = @import("../primitive/elementary_tables.zig");

/// Three words, least significant first: 192 fraction bits unless said otherwise.
pub const Fixed192 = [3]u64;

/// A 128-bit fraction: the value is n / 2^128. The same type as u128, which stays the name
/// for whole numbers (coefficients, powers of ten).
pub const Fixed128 = u128;

/// pack_128_64x64(hi, lo).
pub inline fn pack_128_64x64(hi: u64, lo: u64) u128 {
    return (@as(u128, hi) << 64) | lo;
}

pub inline fn low64(a: u128) u64 {
    return @truncate(a);
}
pub inline fn high64(a: u128) u64 {
    return @truncate(a >> 64);
}

pub inline fn load_fixed192(p: *const [3]u64) Fixed192 {
    return p.*;
}
inline fn top128_fixed192(p: *const [3]u64) Fixed128 {
    return pack_128_64x64(p[2], p[1]);
}
inline fn of128_fixed192(a: u128) Fixed192 {
    return .{ 0, low64(a), high64(a) };
}

/// a + b and the carry out (C's add_fixed192).
pub inline fn add_fixed192(a: Fixed192, b: Fixed192, carry: *u64) Fixed192 {
    const s0 = ft.add64(a[0], b[0], 0);
    const s1 = ft.add64(a[1], b[1], s0.c);
    const s2 = ft.add64(a[2], b[2], s1.c);
    carry.* = s2.c;
    return .{ s0.v, s1.v, s2.v };
}

/// a - b (C's sub_fixed192).
pub inline fn sub_fixed192(a: Fixed192, b: Fixed192) Fixed192 {
    const s0 = ft.sub64(a[0], b[0], 0);
    const s1 = ft.sub64(a[1], b[1], s0.c);
    const s2 = ft.sub64(a[2], b[2], s1.c);
    return .{ s0.v, s1.v, s2.v };
}

pub inline fn product(a: u64, b: u64) u128 {
    return @as(u128, a) * @as(u128, b);
}

/// The high 192 bits of a * b (C's mul_fixed192).
pub inline fn mul_fixed192(a: Fixed192, b: Fixed192) Fixed192 {
    var t: u128 = product(a[0], b[0]);
    t = product(a[0], b[1]) +% high64(t);
    const r1 = low64(t);
    t = product(a[0], b[2]) +% high64(t);
    var r2 = low64(t);
    var r3 = high64(t);
    t = product(a[1], b[0]) +% r1;
    var c = high64(t);
    t = product(a[1], b[1]) +% r2 +% c;
    r2 = low64(t);
    c = high64(t);
    t = product(a[1], b[2]) +% r3 +% c;
    r3 = low64(t);
    const r4 = high64(t);
    t = product(a[2], b[0]) +% r2;
    c = high64(t);
    t = product(a[2], b[1]) +% r3 +% c;
    r3 = low64(t);
    c = high64(t);
    t = product(a[2], b[2]) +% r4 +% c;
    return .{ r3, low64(t), high64(t) };
}

/// The high 192 bits of a * a (C's sqr_fixed192).
pub inline fn sqr_fixed192(a: Fixed192) Fixed192 {
    // The products of two different words, doubled, and the squares of the words.
    var t: u128 = product(a[0], a[1]);
    const c1 = low64(t);
    t = product(a[0], a[2]) +% high64(t);
    const c2 = low64(t);
    t = product(a[1], a[2]) +% high64(t);
    const c3 = low64(t);
    const c4 = high64(t);
    const s0 = product(a[0], a[0]);
    const s1 = product(a[1], a[1]);
    const s2 = product(a[2], a[2]);
    var r: Fixed192 = undefined;
    var s = ft.add64(c1 << 1, high64(s0), 0);
    s = ft.add64((c2 << 1) | (c1 >> 63), low64(s1), s.c);
    s = ft.add64((c3 << 1) | (c2 >> 63), high64(s1), s.c);
    r[0] = s.v;
    s = ft.add64((c4 << 1) | (c3 >> 63), low64(s2), s.c);
    r[1] = s.v;
    r[2] = high64(s2) +% (c4 >> 63) +% s.c;
    return r;
}

/// The high 128 bits of a * b (C's mul_fixed128).
inline fn mul_fixed128(a: Fixed128, b: Fixed128) Fixed128 {
    const a0 = low64(a);
    const a1 = high64(a);
    const b0 = low64(b);
    const b1 = high64(b);
    const x = product(a0, b1);
    const y = product(a1, b0);
    const m = (product(a0, b0) >> 64) +% low64(x) +% low64(y);
    return product(a1, b1) +% (x >> 64) +% (y >> 64) +% (m >> 64);
}

/// r[0 .. na+nb) = a * b (C's mul_u64Array).
pub inline fn mul_u64Array(r: [*]u64, a: [*]const u64, na: usize, b: [*]const u64, nb: usize) void {
    for (0..na + nb) |i| r[i] = 0;
    for (0..na) |i| {
        var c: u64 = 0;
        for (0..nb) |j| {
            const t = product(a[i], b[j]) +% r[i + j] +% c;
            r[i + j] = low64(t);
            c = high64(t);
        }
        r[i + nb] = c;
    }
}

/// r[0 .. 2n) = a * a, as mul_u64Array(r, a, n, a, n) gives it: the products of two
/// different words once, doubled, then the squares of the words (C's sqr_u64Array).
pub inline fn sqr_u64Array(r: [*]u64, a: [*]const u64, n: usize) void {
    for (0..2 * n) |i| r[i] = 0;
    for (0..n) |i| {
        var c: u64 = 0;
        for (i + 1..n) |j| {
            const t = product(a[i], a[j]) +% r[i + j] +% c;
            r[i + j] = low64(t);
            c = high64(t);
        }
        r[i + n] = c;
    }
    var top: u64 = 0;
    for (0..2 * n) |i| {
        const w = r[i];
        r[i] = (w << 1) | top;
        top = w >> 63;
    }
    var c: u64 = 0;
    for (0..n) |i| {
        const s = product(a[i], a[i]);
        const lo = ft.add64(r[2 * i], low64(s), c);
        r[2 * i] = lo.v;
        const hi = ft.add64(r[2 * i + 1], high64(s), lo.c);
        r[2 * i + 1] = hi.v;
        c = hi.c;
    }
}

/// r[0 .. n) = a[0 .. na) >> s, s >= 0 (C's shr_u64Array).
pub inline fn shr_u64Array(r: [*]u64, n: usize, a: [*]const u64, na: usize, s: i64) void {
    const ws: usize = @intCast(s >> 6);
    const bs: u6 = @intCast(s & 63);
    for (0..n) |i| {
        const lo: u64 = if (i + ws < na) a[i + ws] else 0;
        const hi: u64 = if (i + ws + 1 < na) a[i + ws + 1] else 0;
        const back: u6 = @truncate(64 - @as(u7, bs)); // used only when bs != 0
        r[i] = if (bs == 0) lo else ((lo >> bs) | (hi << back));
    }
}

/// a = -a (C's neg_u64Array).
pub inline fn neg_u64Array(a: [*]u64, n: usize) void {
    var b: u64 = 0;
    for (0..n) |i| {
        const s = ft.sub64(0, a[i], b);
        a[i] = s.v;
        b = s.c;
    }
}

/// c * 10^q for c < 10^34 and -80 <= q < 0, as p / 2^(the return value) (C's ofDecimal_u64Array).
pub inline fn ofDecimal_u64Array(p: *[7]u64, c: u128, q: i64) i64 {
    const j = (15 - q) >> 4;
    const m = ft.p10lo(16 * j + q);
    var cw: [3]u64 = undefined;
    var t: u128 = product(low64(c), m);
    cw[0] = low64(t);
    t = product(high64(c), m) +% high64(t);
    cw[1] = low64(t);
    cw[2] = high64(t);
    const ju: usize = @intCast(j);
    mul_u64Array(p, &cw, 3, &tables.FIXED_P10[ju], 4);
    return tables.FIXED_P10_SHIFT[ju];
}

/// |c * 10^q|, below 10^18 and at least 10^-35, as 256 fraction bits and an integer word
/// (C's ofDecimal_fixed64_256).
pub inline fn ofDecimal_fixed64_256(o: *[5]u64, c: u128, q: i64) void {
    if (q >= 0) {
        o[0] = 0;
        o[1] = 0;
        o[2] = 0;
        o[3] = 0;
        o[4] = low64(c) *% ft.p10lo(q);
    } else {
        var p: [7]u64 = undefined;
        const sh = ofDecimal_u64Array(&p, c, q);
        shr_u64Array(o, 5, &p, 7, sh - 256);
    }
}

pub const Unsigned128QuotRem = struct { q: u128, r: u64 };

/// floor(a / 10^k) and a mod 10^k, k from 0 to 19 (C's divPow10_q128r64_128): reciprocal
/// multiplies, no divide.
pub inline fn divPow10_q128r64_128(a: u128, k: i64) Unsigned128QuotRem {
    const qr = dpw.udiv128by64_pow10(high64(a), low64(a), k);
    return .{ .q = pack_128_64x64(qr.hi, qr.lo), .r = qr.r };
}

/// floor((2^128 - 1) / 10^m), m from 1 to 38: 10^-m in 128 fraction bits, low by less
/// than a bit (C's unitOverTen_fixed128).
pub inline fn unitOverTen_fixed128(m_in: i64) Fixed128 {
    var m = m_in;
    var a: u128 = ~@as(u128, 0);
    if (m > 19) {
        a = divPow10_q128r64_128(a, 19).q;
        m -= 19;
    }
    return divPow10_q128r64_128(a, m).q;
}

pub const ExpCoreResult = struct { y: Fixed192, k: i64 };

/// e^x for |x| = o, at most 14200, as y 10^k: y has 188 fraction bits, its error is below 6
/// of the last, and it is 1 or a last bit less, to 10. null, never in practice, when r is
/// not below ln 10 as computed. It overwrites o.
pub inline fn expCore(o: *[5]u64, neg: bool) ?ExpCoreResult {
    const f = o; // the fraction is f[0 .. 4)
    var whole: i64 = @bitCast(o[4]);
    if (neg) { // x, rounded down
        whole = -%whole -% @as(i64, @intFromBool((f[0] | f[1] | f[2] | f[3]) != 0));
        neg_u64Array(f, 4);
    }
    // k, then r in [0, ln 10). The estimate of k is off by at most 1.
    const t = (@as(f64, @floatFromInt(whole)) + @as(f64, @floatFromInt(f[3])) * 0x1p-64) * 0.43429448190325182765;
    var k: i64 = @intFromFloat(t);
    k -= @intFromBool(@as(f64, @floatFromInt(k)) > t);
    const ak: u64 = @abs(k);
    var kl: [5]u64 = undefined;
    var r: [4]u64 = undefined;
    var b: u64 = 0;
    const akw = [1]u64{ak};
    mul_u64Array(&kl, &akw, 1, &tables.FIXED_LN10, 4);
    const ki: i64 = @bitCast(2 *% ak +% kl[4]);
    if (k >= 0) {
        for (0..4) |i| {
            const s = ft.sub64(f[i], kl[i], b);
            r[i] = s.v;
            b = s.c;
        }
        whole = whole -% (ki +% @as(i64, @bitCast(b)));
    } else {
        for (0..4) |i| {
            const s = ft.add64(f[i], kl[i], b);
            r[i] = s.v;
            b = s.c;
        }
        whole = whole +% (ki +% @as(i64, @bitCast(b)));
    }
    if (whole < 0) {
        k -= 1;
        b = 0;
        for (0..4) |i| {
            const s = ft.add64(r[i], tables.FIXED_LN10[i], b);
            r[i] = s.v;
            b = s.c;
        }
        whole = whole +% (2 +% @as(i64, @bitCast(b)));
    } else if ((whole > 2) or ((whole == 2) and (r[3] > tables.FIXED_LN10[3]))) {
        k += 1;
        b = 0;
        for (0..4) |i| {
            const s = ft.sub64(r[i], tables.FIXED_LN10[i], b);
            r[i] = s.v;
            b = s.c;
        }
        whole = whole -% (2 +% @as(i64, @bitCast(b)));
    }
    // r = index1/4 + index2/32 + index3/256 + s, the s < 2^-8 being low by at most 1.1 last bits
    const wholeBits: u32 = @truncate(@as(u64, @bitCast(whole)));
    const index1: u32 = (wholeBits << 2) | @as(u32, @intCast(r[3] >> 62));
    const index2: u32 = @as(u32, @intCast(r[3] >> 59)) & 7;
    const index3: u32 = @as(u32, @intCast(r[3] >> 56)) & 7;
    if (index1 > 9) return null;
    const s: Fixed192 = .{ r[1], r[2], r[3] & ((@as(u64, 1) << 56) - 1) };
    // e = e^s - 1 = s + s^2 (1/2! + s/3! + ... + s^18/20!). The high terms need 128 bits.
    const s2 = pack_128_64x64(s[2], s[1]);
    var h = top128_fixed192(&tables.FIXED_FACT[20]);
    var n: usize = 19;
    while (n >= 9) : (n -= 1) h = top128_fixed192(&tables.FIXED_FACT[n]) +% mul_fixed128(h, s2);
    var p = of128_fixed192(h);
    var none: u64 = 0;
    n = 8;
    while (n >= 2) : (n -= 1) p = add_fixed192(load_fixed192(&tables.FIXED_FACT[n]), mul_fixed192(p, s), &none);
    const e = add_fixed192(s, mul_fixed192(sqr_fixed192(s), p), &none);
    // Last bits of error, all told: e below 2.7, m below 4.5 (2^-192); a below 1.9, and y
    // below 6 (2^-188). Times 10^33, that is below 2^-75 of a unit in the last place.
    var m = load_fixed192(&tables.EXP_T3[index3]);
    m = add_fixed192(add_fixed192(m, e, &none), mul_fixed192(m, e), &none);
    var a = load_fixed192(&tables.EXP_T1[index1]);
    a = add_fixed192(a, mul_fixed192(a, load_fixed192(&tables.EXP_T2[index2])), &none);
    return .{ .y = add_fixed192(a, mul_fixed192(a, m), &none), .k = k };
}

pub const ExpFixedResult = struct { z: u128, aboveHalf: bool, e10: i64 };

/// The same times 10^n or, when less1, minus 1, as its 34 digits z * 10^e10 and whether the
/// fraction after z is above a half; the error is below 2^-window of a unit. With less1 the
/// result must be at least 10^33 (x at least 77). null when that does not decide the
/// rounding, or near the ends of the range. It overwrites o.
pub inline fn expFixed(o: *[5]u64, neg: bool, n: i64, less1: bool, comptime window: u7) ?ExpFixedResult {
    const core = expCore(o, neg) orelse return null;
    const y = core.y;
    const k = core.k;
    const ten = [2]u64{ ft.p10lo(33), ft.p10hi(33) };
    var w: [5]u64 = undefined;
    mul_u64Array(&w, &y, 3, &ten, 2);
    var z = pack_128_64x64((w[3] >> 60) | (w[4] << 4), (w[2] >> 60) | (w[3] << 4));
    var fr = pack_128_64x64((w[2] << 4) | (w[1] >> 60), (w[1] << 4) | (w[0] >> 60));
    if (less1) {
        if (k < 33) return null;
        // 1 is 10^(33 - k) of a unit: the whole unit at k = 33, a fraction of 128 bits up to
        // k = 71, and beyond that below the error.
        var one: u128 = 0;
        if (k == 33) {
            z -%= 1;
        } else if (k - 33 <= 38) {
            one = unitOverTen_fixed128(k - 33);
        }
        if (fr < one) z -%= 1;
        fr -%= one;
    }
    const gap = @as(u128, 1) << (128 - @as(u8, window));
    const half = @as(u128, 1) << 127;
    if ((fr +% gap < 2 *% gap) or (fr -% half +% gap < 2 *% gap)) return null;
    // The last exponent in range is left out, for rounding up to the next.
    const e10 = k + n - 33;
    const ten33 = mpe.powerOfTen128(33);
    if ((z < ten33) or (z >= 10 *% ten33) or (e10 < -6176) or (e10 > 6110)) return null;
    return .{ .z = z, .aboveHalf = fr >= half, .e10 = e10 };
}

/// s += f (C's addFraction).
inline fn addFraction(s: *[4]u64, f: *const [3]u64) void {
    var b: u64 = 0;
    for (0..3) |i| {
        const t = ft.add64(s[i], f[i], b);
        s[i] = t.v;
        b = t.c;
    }
    s[3] +%= b;
}

/// s += k (whole + f / 2^256), to within a last bit (C's addMultiple).
pub inline fn addMultiple(s: *[4]u64, f: *const [4]u64, whole: u64, k: i64) void {
    const a: u64 = @abs(k);
    var p: [5]u64 = undefined;
    const aw = [1]u64{a};
    mul_u64Array(&p, &aw, 1, f, 4);
    p[4] +%= whole *% a;
    var b: u64 = 0;
    if (k >= 0) {
        for (0..4) |i| {
            const t = ft.add64(s[i], p[i + 1], b);
            s[i] = t.v;
            b = t.c;
        }
    } else {
        for (0..4) |i| {
            const t = ft.sub64(s[i], p[i + 1], b);
            s[i] = t.v;
            b = t.c;
        }
    }
}

/// v = (1 + v) a / 2^bits - 1, exactly, with a / 2^bits just above 1 / (1 + v) (C's shrink).
inline fn shrink(v: *[3]u64, a: u64, comptime bits: u6) void {
    var w: [4]u64 = undefined;
    const aw = [1]u64{a};
    mul_u64Array(&w, &aw, 1, v, 3);
    w[3] +%= a;
    const back: u6 = 64 - @as(u7, bits);
    for (0..3) |i| v[i] = (w[i] >> bits) | (w[i + 1] << back);
}

/// s += ln(1 + v), to within 3 last bits. It overwrites v (C's lnCore).
pub inline fn lnCore(v: *[3]u64, s: *[4]u64) void {
    var i: usize = @intCast(v[2] >> 61);
    addFraction(s, &tables.LOG_T1[i]);
    shrink(v, tables.LOG_A1[i], 6);
    i = @intCast(v[2] >> 58);
    addFraction(s, &tables.LOG_T2[i]);
    shrink(v, tables.LOG_A2[i], 9);
    i = @intCast(v[2] >> 55);
    addFraction(s, &tables.LOG_T3[i]);
    shrink(v, tables.LOG_A3[i], 12);
    // ln(1 + z) = z - z^2 (1/2 - z/3 + ... - z^23/25). The high terms need 128 bits.
    const z = load_fixed192(v);
    const z2 = pack_128_64x64(z[2], z[1]);
    var h = top128_fixed192(&tables.FIXED_INV[25]);
    var n: usize = 24;
    while (n >= 9) : (n -= 1) h = top128_fixed192(&tables.FIXED_INV[n]) -% mul_fixed128(h, z2);
    var p = of128_fixed192(h);
    n = 8;
    while (n >= 2) : (n -= 1) p = sub_fixed192(load_fixed192(&tables.FIXED_INV[n]), mul_fixed192(p, z));
    const l = sub_fixed192(z, mul_fixed192(sqr_fixed192(z), p));
    addFraction(s, &l);
}

/// |ln(1 + d * 10^q)| or, when neg, |ln(1 - d * 10^q)|, as m / 2^(the return value), for
/// d * 10^q below 2^-16. The error is below 2^-187 of it (C's lnNear1).
pub inline fn lnNear1(d: u128, q: i64, neg: bool, m: *[4]u64) i64 {
    var p: [7]u64 = undefined;
    const sh = ofDecimal_u64Array(&p, d, q);
    var top: usize = 6;
    while (p[top] == 0) top -= 1;
    const cut = 64 * @as(i64, @intCast(top)) + ft.bitLen_u64(p[top]) - 192;
    var z: Fixed192 = undefined; // |x - 1| = z / 2^(192 + g), and the same as a fraction
    var f: Fixed192 = undefined;
    shr_u64Array(&z, 3, &p, 7, cut);
    const g = sh - cut - 192;
    shr_u64Array(&f, 3, &z, 3, g);
    var h = load_fixed192(&tables.FIXED_INV[13]);
    var carry: u64 = 0;
    var n: usize = 12;
    while (n >= 2) : (n -= 1) {
        const t = mul_fixed192(h, f);
        h = if (neg) add_fixed192(load_fixed192(&tables.FIXED_INV[n]), t, &carry) else sub_fixed192(load_fixed192(&tables.FIXED_INV[n]), t);
    }
    const t = mul_fixed192(z, mul_fixed192(f, h));
    carry = 0;
    const y = if (neg) add_fixed192(z, t, &carry) else sub_fixed192(z, t);
    m[0] = y[0];
    m[1] = y[1];
    m[2] = y[2];
    m[3] = carry;
    return 192 + g;
}
