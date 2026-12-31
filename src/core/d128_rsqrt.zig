// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 9.2 rSqrt(x) = 1/sqrt(x), correctly rounded in every rounding
//! direction, in whole numbers as squareRoot is. An exact result takes the preferred exponent
//! -floor(Q(x)/2). rSqrt(±0) is ±inf with divideByZero; rSqrt(+inf) is +0.
//!
//! Ported from decimal128-c (core/src/D128RSqrt.c and core/include/D128RSqrt.h): for
//! x = c * 10^q with q even (an odd q gives 10c and q - 1), 1/sqrt(x) = sqrt(10^m / c) *
//! 10^-((m + q)/2) for an even m chosen so that R = floor(10^m / c) has 75 or 76 digits. Its
//! floor square root s has 38 or 39 digits, and the remainders of the division and of the root
//! give where 1/sqrt(x) lies against s and s + 1/2 exactly: correctly rounded in every rounding
//! direction, the exact results included. An exact result takes the preferred exponent
//! -floor(Q(x)/2) (IEEE 754-2019 9.2.2), or as near to it as 34 digits allow. 1/sqrt(x) is
//! between 10^-3073 and 10^3089, so it neither overflows nor underflows.

const dpw = @import("../primitive/div_pow10_u64_reciprocal.zig"); // udiv128_pow10, udiv128by64_pow10
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const finalize = @import("finalize.zig"); // finalize_256_ctxnull
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const U256 = @import("../primitive/u256.zig").U256;
const ft = @import("finalize_tte.zig"); // digitLen_u128, pow10_4, p10lo, sub64
const fx = @import("fixed_point_exp_log.zig"); // mul_u64Array, sqr_u64Array, pack_128_64x64
const mpe = @import("multi_precision_elementary.zig"); // divideU64Strings
const stripmod = @import("d128_strip_trailing_zeros.zig"); // d128_stripTrailingZeros
const u256_sqrt = @import("u256_sqrt.zig"); // isqrtFloor
const verify = @import("../verify.zig").verify;
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

pub fn d128_rSqrt_tte(x: D128) D128 {
    return d128_rSqrt_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_rSqrt_rnd(x: D128, rnd: Round) D128 {
    return d128_rSqrt_rnd_ctxnull(x, rnd, null);
}
pub fn d128_rSqrt_ctx(x: D128, ctx: *Context) D128 {
    return d128_rSqrt_rnd_ctxnull(x, ctx.round, ctx);
}

pub fn d128_rSqrt_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_rSqrt_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isFinite(x)) {
        if (d.d128_isZero(x)) {
            // rSqrt(±0) = ±inf, a pole: divideByZero (IEEE 754-2019 9.2.1).
            return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, d.d128_signFlag(x));
        }
        if (d.d128_signFlag(x)) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .SQUARE_ROOT_OF_NEG_FINITE_NON_ZERO, d.D128_QNAN0);
        }
        return rSqrtFnz(x, rounding, ctxnull);
    }
    if (d.d128_isNaN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isInfinite(x), "");
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .SQUARE_ROOT_OF_NEG_INFINITY, d.D128_QNAN0);
    }
    return d.d128_zero(false, 0); // rSqrt(+inf) = +0, no exception
}

/// The number of words of w[0 ..< n] up to its top nonzero one, at least 1.
inline fn significantU64Indicator(w: [*]const u64, nIn: usize) usize {
    var n = nIn;
    while ((n > 1) and (w[n - 1] == 0)) n -= 1;
    return n;
}

/// Whether w (n words) is a multiple of 10^k, k at most 19.
inline fn isMultipleOfPow10(w: [*]const u64, n: usize, k: i64) bool {
    var rem: u64 = 0;
    var i: usize = n;
    while (i > 0) {
        i -= 1;
        rem = dpw.udiv128_pow10(rem, w[i], k).r;
    }
    return rem == 0;
}

fn rSqrtFnz(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const cx = d.d128_u128(x).v;
    const q = d.d128_qExp(x);
    var c = [2]u64{ fx.lo64(cx), fx.hi64(cx) };
    var qe = q;
    if ((q & 1) != 0) { // 10c * 10^(q - 1), below 10^35 < 2^117
        const ten = (cx << 3) +% (cx << 1);
        c[0] = fx.lo64(ten);
        c[1] = fx.hi64(ten);
        qe = q - 1;
    }
    const dc = ft.digitLen_u128(c[0], c[1]);
    const m = 74 + dc + ((74 + dc) & 1); // even; 10^m / c is in (10^(m - d), 10^(m - d + 1)]
    // N = 10^m, m at most 110: below 2^366.
    const m1 = @min(m, 77);
    const m2 = m - m1;
    const t1 = ft.pow10_4(m1);
    const t2 = ft.pow10_4(m2);
    var n: [8]u64 = undefined;
    fx.mul_u64Array(&n, &t1, 4, &t2, 4);
    const nn = significantU64Indicator(&n, 8);
    const nc = significantU64Indicator(&c, 2);
    // R = floor(N / c), below 10^76 < 2^253, and whether anything is left over.
    var quotient = [_]u64{0} ** mpe.U64_STRING_MAX_COUNT;
    const fraction = mpe.divideU64Strings(&quotient, &n, nn, &c, nc);
    const r = [4]u64{ quotient[0], quotient[1], quotient[2], quotient[3] };
    const R = U256.new(@bitCast(r[0]), @bitCast(r[1]), @bitCast(r[2]), @bitCast(r[3]));
    const sU = u256_sqrt.isqrtFloor(R); // s^2 <= R < (s + 1)^2
    const s = [4]u64{ @bitCast(sU.dw0()), @bitCast(sU.dw1()), @bitCast(sU.dw2()), @bitCast(sU.dw3()) };
    // rem = R - s^2, at most 2s
    var sq: [8]u64 = undefined;
    var rem: [4]u64 = undefined;
    var b: u64 = 0;
    fx.sqr_u64Array(&sq, &s, 4);
    for (0..4) |i| {
        const t = ft.sub64(r[i], sq[i], b);
        rem[i] = t.v;
        b = t.c;
    }
    // N / c - s^2 = rem + f, with f = (N mod c) / c in [0, 1). Against (s + 1/2)^2 - s^2 =
    // s + 1/4: rem < s is below a half, rem > s above; at rem = s it is f against 1/4.
    var cmp: i64 = 0;
    {
        var i: usize = 4;
        while (i > 0 and cmp == 0) {
            i -= 1;
            cmp = if (rem[i] < s[i]) -1 else (if (rem[i] > s[i]) @as(i64, 1) else 0);
        }
    }
    const remZero = (rem[0] | rem[1] | rem[2] | rem[3]) == 0;
    var res: Residue = undefined;
    if (remZero and !fraction) {
        res = residue.RESIDUE_EXACT;
    } else if (cmp < 0) {
        res = residue.RESIDUE_LT_HALF;
    } else if (cmp > 0) {
        res = residue.RESIDUE_GT_HALF;
    } else {
        // N mod c = N - R c, below c < 2^117; 4 (N mod c) against c.
        var rc: [6]u64 = undefined;
        fx.mul_u64Array(&rc, &r, 4, &c, 2);
        const l0 = ft.sub64(n[0], rc[0], 0);
        const l1 = ft.sub64(n[1], rc[1], l0.c);
        const four = fx.pack_128_64x64(l1.v, l0.v) << 2;
        const cc = fx.pack_128_64x64(c[1], c[0]);
        res = if (four < cc) residue.RESIDUE_LT_HALF else (if (cc < four) residue.RESIDUE_GT_HALF else residue.RESIDUE_HALF);
    }
    const resultQExp = -@divTrunc(qe + m, 2); // qe and m even
    const result = finalize.finalize_256_ctxnull(false, resultQExp, sU, res, rounding, ctxnull);
    if (res == residue.RESIDUE_EXACT) {
        // Exact if the digits the rounding dropped were zeros; then the preferred exponent
        // -floor(Q(x)/2), or as near as 34 digits allow.
        const sd = ft.digitLen_u128(s[0], s[1]); // s <= 10^38 < 2^127
        if (sd > 34 and !isMultipleOfPow10(&s, 2, sd - 34)) return result;
        const maxToStrip = -(q >> 1) - d.d128_qExp(result);
        if (maxToStrip > 0) return stripmod.d128_stripTrailingZeros(result, maxToStrip);
    }
    return result;
}
