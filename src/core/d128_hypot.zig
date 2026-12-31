// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 9.2 hypot(x, y) = sqrt(x^2 + y^2), correctly rounded in every rounding
//! direction (decimal128-c-libbid's method: the exact whole-number root of the exact sum of
//! squares). An exact result takes the preferred exponent min(Q(x), Q(y)).
//!
//! Ported from decimal128-c (core/src/D128Hypot.c and core/include/D128Hypot.h), which ported
//! it from decimal128-c-libbid 7180e91 (src/bid128_hypot.c, d128bid_hypot): both operands as
//! whole numbers of a common power of ten, below 10^54, their squares summed exactly, and the
//! whole-number square root of the sum with whether it is exact. That decides every result,
//! rounded once: correctly rounded in every rounding direction. An exact result takes the
//! preferred exponent min(Q(x), Q(y)) (IEEE 754-2019 9.2.2), or as near to it as 34 digits
//! allow.
//!
//! In Zig: C's unsigned arithmetic wraps (+%, -%) wherever C's does, mixed shift, bitwise and
//! arithmetic expressions are parenthesized as C groups them, and rootExact starts from the
//! same double expressions as C.

const dpw = @import("../primitive/div_pow10_u64_reciprocal.zig"); // udiv128_pow10, udiv128by64_pow10
const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const finalize = @import("finalize.zig"); // finalize_128_ctxnull
const residue = @import("../primitive/residue.zig");
const mul_pow10 = @import("../primitive/mul_pow10.zig"); // mulPow10_128_128, mulPow10_256_128
const Residue = residue.Residue;
const U128 = @import("../primitive/u128.zig").U128;
const ft = @import("finalize_tte.zig"); // digitLen_u128, bitLen_u64, p10lo, add64, sub64
const fx = @import("fixed_point_exp_log.zig"); // Fixed192, *_fixed192, mul_u64Array, sqr_u64Array, shr_u64Array
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

const Fixed192 = fx.Fixed192;

pub fn d128_hypot_tte(x: D128, y: D128) D128 {
    return d128_hypot_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_hypot_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_hypot_rnd_ctxnull(x, y, rnd, null);
}
pub fn d128_hypot_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_hypot_rnd_ctxnull(x, y, ctx.round, ctx);
}

pub fn d128_hypot_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_hypot_rnd_ctxnull(x, y, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isFiniteNonzero(x) and d.d128_isFiniteNonzero(y)) {
        return hypotFnzFnz(x, y, rounding, ctxnull);
    }
    return hypotSpecial(x, y, ctxnull);
}

/// NaNs, infinities and zeros (IEEE 754-2019 9.2.1): hypot(±inf, qNaN) and hypot(qNaN, ±inf)
/// are +inf; a signaling NaN signals invalid; hypot(±0, ±0) is +0. A zero gives the other
/// operand's magnitude, exactly.
fn hypotSpecial(x: D128, y: D128, ctxnull: ?*Context) D128 {
    if (d.d128_isNaN(x) or d.d128_isNaN(y)) {
        if ((d.d128_isInfinite(x) and d.d128_isQuietNaN(y)) or (d.d128_isQuietNaN(x) and d.d128_isInfinite(y))) {
            return d.D128_POS_INFINITY;
        }
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    if (d.d128_isInfinite(x) or d.d128_isInfinite(y)) {
        return d.D128_POS_INFINITY;
    }
    // A zero: the other operand's magnitude, with the smaller of the two exponents, or as near
    // to it as 34 digits allow.
    const qx = d.d128_qExp(x);
    const qy = d.d128_qExp(y);
    const low = @min(qx, qy);
    if (d.d128_isZero(x) and d.d128_isZero(y)) {
        return d.d128_zero(false, low);
    }
    const other = if (d.d128_isZero(x)) y else x;
    const c = d.d128_u128(other).v;
    const q = d.d128_qExp(other);
    const room = 34 - ft.digitLen_u128(fx.lo64(c), fx.hi64(c));
    const pad = @min(q - low, room);
    var padded = c;
    if (pad > 0) {
        padded = mul_pow10.mulPow10_128_128(@bitCast(fx.lo64(c)), @bitCast(fx.hi64(c)), pad).v;
    }
    return D128.from_sign_qexp_coeff(false, q - pad, U128{ .v = padded });
}

/// The quotient and remainder of (hi:lo) by dv, for hi < dv (C's udiv128).
inline fn divide128By64(hi: u64, lo: u64, dv: u64) struct { q: u64, r: u64 } {
    const q: u64 = @intCast(((@as(u128, hi) << 64) | lo) / dv);
    return .{ .q = q, .r = lo -% (q *% dv) };
}

/// r = floor(sqrt(n)), of at most 188 bits, and whether it is exact.
fn rootExact(r: *[3]u64, n: *const [6]u64) bool {
    var top: usize = 5;
    while (n[top] == 0) top -= 1;
    const sh: i64 = (384 - 64 * @as(i64, @intCast(top)) - ft.bitLen_u64(n[top])) & ~@as(i64, 1); // n 2^sh / 2^384 is in [1/4, 1)
    var m: [6]u64 = undefined;
    {
        const ws: i64 = sh >> 6;
        const bs: u6 = @intCast(sh & 63);
        var i: i64 = 5;
        while (i >= 0) : (i -= 1) {
            const hi: u64 = if (i >= ws) n[@intCast(i - ws)] else 0;
            const lo: u64 = if (i - 1 >= ws) n[@intCast(i - ws - 1)] else 0;
            m[@intCast(i)] = if (bs == 0) hi else ((hi << bs) | (lo >> @intCast(64 - @as(u7, bs))));
        }
    }
    const a = fx.load_fixed192(m[3..6]);
    // q = 1 / (2 sqrt a), in (1/2, 1]: from 50 bits by two Newton steps
    const dbl: f64 = 0.5 / @sqrt(@as(f64, @floatFromInt(a[2])) * 0x1p-64);
    var q: Fixed192 = .{ 0, 0, if (dbl >= 0.99999999999999) ~@as(u64, 0) else @as(u64, @intFromFloat(dbl * 0x1p64)) };
    const quarter: Fixed192 = .{ 0, 0, @as(u64, 1) << 62 };
    var none: u64 = 0;
    for (0..2) |_| {
        const u = fx.mul_fixed192(fx.sqr_fixed192(q), a); // near 1/4
        const below = u[2] < quarter[2];
        var t = if (below) fx.sub_fixed192(quarter, u) else fx.sub_fixed192(u, quarter);
        t = fx.mul_fixed192(t, q);
        t = fx.add_fixed192(&none, t, t);
        q = if (below) fx.add_fixed192(&none, q, t) else fx.sub_fixed192(q, t);
    }
    const s = fx.mul_fixed192(a, q); // sqrt(a) / 2, low by a few last bits
    fx.shr_u64Array(r, 3, &s, 3, @divTrunc(sh, 2) - 1);
    var p: [6]u64 = undefined;
    while (true) { // r is right, or off by one
        fx.sqr_u64Array(&p, r, 3);
        var b: u64 = 0;
        var e: [6]u64 = undefined;
        var any: u64 = 0;
        for (0..6) |i| {
            const sb = ft.sub64(n[i], p[i], b);
            e[i] = sb.v;
            b = sb.c;
            any |= e[i];
        }
        if (b != 0) {
            const s0 = ft.sub64(r[0], 1, 0);
            r[0] = s0.v;
            const s1 = ft.sub64(r[1], 0, s0.c);
            r[1] = s1.v;
            r[2] -%= s1.c;
            continue;
        }
        if (any == 0) return true;
        const two = [3]u64{ r[0] << 1, (r[1] << 1) | (r[0] >> 63), (r[2] << 1) | (r[1] >> 63) };
        if ((e[5] | e[4] | e[3]) == 0) {
            const more = if (e[2] != two[2]) (e[2] > two[2]) else (if (e[1] != two[1]) (e[1] > two[1]) else (e[0] > two[0]));
            if (!more) return false;
        }
        const a0 = ft.add64(r[0], 1, 0);
        r[0] = a0.v;
        const a1 = ft.add64(r[1], 0, a0.c);
        r[1] = a1.v;
        r[2] +%= a1.c;
    }
}

/// z * 10^e, and residue for what follows it, rounded.
inline fn hypotResult(z: u128, e: i64, res: Residue, rounding: Round, ctxnull: ?*Context) D128 {
    return finalize.finalize_128_ctxnull(false, e, U128{ .v = z }, res, rounding, ctxnull);
}

fn hypotFnzFnz(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    var a = d.d128_u128(x).v;
    var b = d.d128_u128(y).v;
    var qa = d.d128_qExp(x);
    var qb = d.d128_qExp(y);
    // The power of ten just above each operand's first digit.
    var sa = qa + ft.digitLen_u128(fx.lo64(a), fx.hi64(a));
    var sb = qb + ft.digitLen_u128(fx.lo64(b), fx.hi64(b));
    if (sa < sb) {
        std.mem.swap(u128, &a, &b);
        std.mem.swap(i64, &qa, &qb);
        std.mem.swap(i64, &sa, &sb);
    }
    if (sa - sb >= 20) { // a, and a relative 10^-38 at most
        const k = 34 - (sa - qa);
        const padded = mul_pow10.mulPow10_128_128(@bitCast(fx.lo64(a)), @bitCast(fx.hi64(a)), k);
        return hypotResult(padded.v, qa - k, residue.RESIDUE_LT_HALF, rounding, ctxnull);
    }
    // Both as whole numbers of 10^e, below 10^54, with at least 36 digits in the larger.
    const low = @min(qa, qb);
    var e = low;
    if (sa - e < 36) e = sa - 36;
    const ua = mul_pow10.mulPow10_256_128(@bitCast(fx.lo64(a)), @bitCast(fx.hi64(a)), qa - e);
    const vb = mul_pow10.mulPow10_256_128(@bitCast(fx.lo64(b)), @bitCast(fx.hi64(b)), qb - e);
    const u = [4]u64{ @bitCast(ua.dw0()), @bitCast(ua.dw1()), @bitCast(ua.dw2()), @bitCast(ua.dw3()) };
    const v = [4]u64{ @bitCast(vb.dw0()), @bitCast(vb.dw1()), @bitCast(vb.dw2()), @bitCast(vb.dw3()) };
    var p: [6]u64 = undefined;
    var s: [6]u64 = undefined;
    var r: [3]u64 = undefined;
    fx.sqr_u64Array(&p, &u, 3);
    fx.sqr_u64Array(&s, &v, 3);
    var c: u64 = 0;
    for (0..6) |i| {
        const t = ft.add64(p[i], s[i], c);
        s[i] = t.v;
        c = t.c;
    }
    const exact = rootExact(&r, &s);
    var drop = sa - e - 36; // the root has sa - e or sa - e + 1 digits; keep 36 or 37
    if (exact and (drop == 0)) {
        // Back to the exponent 10^low, or as near as 34 digits allow
        var z = fx.pack_128_64x64(r[1], r[0]);
        while (e < low) {
            const q10 = fx.divPow10_q128r64_128(z, 1);
            if (q10.r != 0) break;
            z = q10.q;
            e += 1;
        }
        return hypotResult(z, e, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    var sticky: u64 = @intFromBool(!exact);
    while (drop > 0) : (drop -= 18) {
        const step = @min(drop, 18);
        var rem: u64 = 0;
        var i: usize = 3;
        while (i > 0) {
            i -= 1;
            const qr = dpw.udiv128_pow10(rem, r[i], step);
            r[i] = qr.q;
            rem = qr.r;
        }
        sticky |= rem;
        e += step;
    }
    return hypotResult(fx.pack_128_64x64(r[1], r[0]), e, if (sticky != 0) residue.RESIDUE_LT_HALF else residue.RESIDUE_EXACT, rounding, ctxnull);
}
