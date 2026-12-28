// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Fused multiply-add: x * y + a with a single rounding (IEEE 754-2019).
//! `d128_fma_rnd_ctxnull` is the general body; the `_tte`, `_rnd` and `_ctx` forms are
//! thin specializations. The fast path (product fits in 128 bits, exponent in range, a
//! finite) makes the product an exact D128 and reuses add. The slow path keeps the
//! product as a wide U256, widens a to U256, aligns, adds and finalizes once, so the
//! whole fma rounds exactly once.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const add = @import("d128_arith_add.zig");
const finalize = @import("finalize.zig");
const div_pow10 = @import("div_pow10.zig");
const mul_pow10 = @import("../primitive/mul_pow10.zig");
const mul_256_128x128 = @import("../primitive/u256_mul.zig").mul_256_128x128;
const addsub256 = @import("../primitive/u256_addsub.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const ushr_64_64 = @import("../primitive/tier0.zig").ushr_64_64;
const U128 = @import("../primitive/u128.zig").U128;
const U256 = @import("../primitive/u256.zig").U256;
const verify = @import("../verify.zig").verify;
const tte = @import("finalize_tte.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");
const mul64 = tte.mul64;
const add64 = tte.add64;
const sub64 = tte.sub64;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}
inline fn imax(a: i64, b: i64) i64 {
    return if (a > b) a else b;
}

/// `d128_fma_rnd_ctxnull` is the general body; the `_tte` (bare), `_rnd`,
/// and `_ctx` forms are thin specializations.
pub fn d128_fma_rnd_ctxnull(x: D128, y: D128, av: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_fma_rnd_ctxnull(x, y, av, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    const prod = mul_256_128x128(x.ubdLo64, d.d128_hi49(x), y.ubdLo64, d.d128_hi49(y));
    const prodQExp = d.d128_qExp(x) + d.d128_qExp(y);
    const prodSignFlag = d.d128_signFlag(x) != d.d128_signFlag(y);
    // Fast path: product fits 128 bits, exponent in range, x, y and a finite.
    // x and y must be checked too: a special's qExp is an encoding code, and a
    // zero coefficient makes the product "fit", so the range test alone lets
    // Inf/NaN times a low-exponent zero through (CairoVectorsWorkOrder.md §3.2).
    if (((prod.dw3() | prod.dw2()) == 0) and (ushr_64_64(prod.dw1(), 48) == 0) and (prodQExp >= -6176) and (prodQExp <= 6111) and d.d128_isFinite(x) and d.d128_isFinite(y) and d.d128_isFinite(av)) {
        const product = D128.from_sign_qexp_coeff(prodSignFlag, prodQExp, U128{ .v = prod.lo() });
        return add.d128_add_rnd_ctxnull(product, av, rounding, ctxnull);
    }
    return fmaSlow_rnd_ctxnull(x, y, av, prod, rounding, ctxnull);
}

/// d128_fma_tte is the ties-to-even x * y + a without a context, in one frame for
/// finite nonzero operands (GoUbdKernelGapWorkOrder.md, FMA). The product p is formed
/// exactly (up to 68 digits); m is the operand with the larger exponent and n the
/// other, G apart.
///
///   - Exact alignment (digits(m) + G <= 76): m * 10^G +- n is exact in four words at
///     n's exponent, and is rounded once to 34 digits: half of 10^j is added and one
///     reciprocal division by 10^j (divRemPow10_256) gives the quotient; a zero
///     remainder is a tie (made even). An exact cancellation is +0.
///   - The addend far above the product (m = a, past exact alignment): a is scaled to
///     34 digits and p / 10^d, rounded half up the same way, is added or subtracted, as
///     in d128_add_tte's rounding path; a sum of 35 digits is rounded once more from
///     the truncated sum and whether anything below is nonzero.
///
/// A product of at most 112 bits is packed and added by d128_add_tte. Everything else
/// (specials, zeros, a product far above the addend, results that leave the format or
/// lose a digit) goes to d128_fma_rnd_ctxnull, which gives the same value there.
pub fn d128_fma_tte(x: D128, y: D128, a: D128) D128 {
    const xl: u64 = @bitCast(x.ubdLo64);
    const xh: u64 = @bitCast(d.d128_hi49(x));
    const yl: u64 = @bitCast(y.ubdLo64);
    const yh: u64 = @bitCast(d.d128_hi49(y));
    const al: u64 = @bitCast(a.ubdLo64);
    const ah: u64 = @bitCast(d.d128_hi49(a));
    if (!d.d128_bothFinite(x, y) or !d.d128_isFinite(a) or ((xl | xh) == 0) or ((yl | yh) == 0) or ((al | ah) == 0)) {
        return d128_fma_rnd_ctxnull(x, y, a, Round.ROUND_TIES_TO_EVEN, null);
    }
    // The product, four words.
    const m00 = mul64(xl, yl);
    const m01 = mul64(xl, yh);
    const m10 = mul64(xh, yl);
    const m11 = mul64(xh, yh);
    const s1a = add64(m00.hi, m01.lo, 0);
    const s1b = add64(s1a.v, m10.lo, 0);
    const s2a = add64(m01.hi, m10.hi, s1a.c);
    const s2b = add64(s2a.v, m11.lo, s1b.c);
    const p0 = m00.lo;
    const p1 = s1b.v;
    const p2 = s2b.v;
    const p3 = m11.hi +% s2a.c +% s2b.c;
    const ep = d.d128_qExp(x) + d.d128_qExp(y);
    const ea = d.d128_qExp(a);
    const pSign = (x.ubdHi64 ^ y.ubdHi64) & (1 << 49);
    const aSign = a.ubdHi64 & (1 << 49);
    if (((p3 | p2) == 0) and ((p1 >> 48) == 0) and (ep >= -6176) and (ep <= 6111)) {
        return add.d128_add_tte(D128.new(@bitCast(p0), (ep << 50) | pSign | @as(i64, @bitCast(p1))), a);
    }
    const dp = tte.digitLen_u256(p0, p1, p2, p3);
    const da = tte.digitLen_u128(al, ah);

    // The exact sum, or a scaled to 34 digits.
    var s0: u64 = undefined;
    var s1: u64 = undefined;
    var s2: u64 = 0;
    var s3: u64 = 0;
    var exp: i64 = undefined;
    var sign: i64 = undefined;
    if (((ep >= ea) and (dp + ep - ea <= 76)) or ((ea > ep) and (da + ea - ep <= 76))) {
        // Exact alignment: m * 10^G at n's exponent, then +- n.
        const pFirst = ep >= ea;
        var mw = if (pFirst) [4]u64{ p0, p1, p2, p3 } else [4]u64{ al, ah, 0, 0 };
        const nw = if (pFirst) [4]u64{ al, ah, 0, 0 } else [4]u64{ p0, p1, p2, p3 };
        const mSign = if (pFirst) pSign else aSign;
        const g = if (pFirst) ep - ea else ea - ep;
        exp = if (pFirst) ea else ep;
        const nSign = (pSign ^ aSign) ^ mSign;
        if (g > 0) {
            const sc = mul_pow10.mulPow10_256_256(@bitCast(mw[0]), @bitCast(mw[1]), @bitCast(mw[2]), @bitCast(mw[3]), g);
            mw = .{ @bitCast(sc.dw0()), @bitCast(sc.dw1()), @bitCast(sc.dw2()), @bitCast(sc.dw3()) };
        }
        sign = mSign;
        if (pSign == aSign) {
            const c0 = add64(mw[0], nw[0], 0);
            const c1 = add64(mw[1], nw[1], c0.c);
            const c2 = add64(mw[2], nw[2], c1.c);
            s0 = c0.v;
            s1 = c1.v;
            s2 = c2.v;
            s3 = mw[3] +% nw[3] +% c2.c;
        } else {
            const c0 = sub64(mw[0], nw[0], 0);
            const c1 = sub64(mw[1], nw[1], c0.c);
            const c2 = sub64(mw[2], nw[2], c1.c);
            const c3 = sub64(mw[3], nw[3], c2.c);
            s0 = c0.v;
            s1 = c1.v;
            s2 = c2.v;
            s3 = c3.v;
            if (c3.c != 0) {
                // n was the larger: negate, take its sign.
                const g0 = sub64(0, s0, 0);
                const g1 = sub64(0, s1, g0.c);
                const g2 = sub64(0, s2, g1.c);
                const g3 = sub64(0, s3, g2.c);
                s0 = g0.v;
                s1 = g1.v;
                s2 = g2.v;
                s3 = g3.v;
                sign = nSign;
            }
            if (((s0 | s1 | s2 | s3) == 0) and (exp >= -6176) and (exp <= 6111)) {
                return D128.new(0, exp << 50); // an exact cancellation: +0
            }
        }
        // Rounded once to 34 digits.
        const j = tte.digitLen_u256(s0, s1, s2, s3) - 34;
        if (j > 0) {
            if (exp + j < -6176) {
                // The subnormal range removes more digits than the precision does.
                return d128_fma_rnd_ctxnull(x, y, a, Round.ROUND_TIES_TO_EVEN, null);
            }
            const hw = tte.pow10_4(j);
            const h0 = (hw[0] >> 1) | (hw[1] << 63);
            const h1 = (hw[1] >> 1) | (hw[2] << 63);
            const h2 = (hw[2] >> 1) | (hw[3] << 63);
            const h3 = hw[3] >> 1;
            const c0 = add64(s0, h0, 0);
            const c1 = add64(s1, h1, c0.c);
            const c2 = add64(s2, h2, c1.c);
            const qr = tte.divRemPow10_256(c0.v, c1.v, c2.v, s3 +% h3 +% c2.c, j);
            s0 = qr.q0;
            s1 = qr.q1;
            s2 = 0; // the quotient is below 10^34 + 1
            s3 = 0;
            if ((qr.r0 | qr.r1 | qr.r2 | qr.r3) == 0) {
                s0 &= ~@as(u64, 1); // a tie: the even neighbour
            }
            exp += j;
            if ((s1 == tte.p10hi(34)) and (s0 == tte.p10lo(34))) {
                s0 = tte.p10lo(33);
                s1 = tte.p10hi(33);
                exp += 1;
            }
        }
    } else if (ea > ep) {
        // The addend far above the product: a scaled to 34 digits, p / 10^d rounded half
        // up beside it (d > 42 here, so the quotient is small; past 76, p is below half a
        // unit and only says the result is inexact).
        const m = 34 - da;
        const t0 = tte.p10lo(m);
        const t1 = tte.p10hi(m);
        const am = mul64(al, t0);
        s1 = am.hi +% al *% t1 +% ah *% t0;
        s0 = am.lo;
        exp = ea - m;
        const dd = exp - ep;
        var q0: u64 = 0;
        var q1: u64 = 0;
        var rbZero = false;
        var rbBelowHalf = false;
        var rbHalf = false;
        if (dd <= 76) {
            const hw = tte.pow10_4(dd);
            const h0 = (hw[0] >> 1) | (hw[1] << 63);
            const h1 = (hw[1] >> 1) | (hw[2] << 63);
            const h2 = (hw[2] >> 1) | (hw[3] << 63);
            const h3 = hw[3] >> 1;
            const c0 = add64(p0, h0, 0);
            const c1 = add64(p1, h1, c0.c);
            const c2 = add64(p2, h2, c1.c);
            const qr = tte.divRemPow10_256(c0.v, c1.v, c2.v, p3 +% h3 +% c2.c, dd);
            q0 = qr.q0;
            q1 = qr.q1;
            rbZero = (qr.r0 | qr.r1 | qr.r2 | qr.r3) == 0;
            var lt = sub64(qr.r0, h0, 0).c;
            lt = sub64(qr.r1, h1, lt).c;
            lt = sub64(qr.r2, h2, lt).c;
            lt = sub64(qr.r3, h3, lt).c;
            rbBelowHalf = lt != 0;
            rbHalf = (qr.r0 == h0) and (qr.r1 == h1) and (qr.r2 == h2) and (qr.r3 == h3);
        }
        sign = aSign; // a scaled is the larger magnitude
        if (pSign == aSign) {
            const c0 = add64(s0, q0, 0);
            s0 = c0.v;
            s1 = s1 +% q1 +% c0.c;
            const bw0 = sub64(s0, tte.p10lo(34), 0);
            const bw = sub64(s1, tte.p10hi(34), bw0.c).c;
            if (bw == 0) {
                // 35 digits: rounded once more, at exp + 1, from the truncated sum and
                // whether anything below it is nonzero.
                if ((dd <= 76) and rbBelowHalf) {
                    const r1 = sub64(s0, 1, 0);
                    s0 = r1.v;
                    s1 -%= r1.c;
                }
                const sticky = (dd > 76) or !rbHalf;
                const qr = tte.divRemPow10_recip128(s0, s1, 1);
                s0 = qr.q0;
                s1 = qr.q1;
                const u = qr.r0;
                if ((u > 5) or ((u == 5) and (sticky or ((s0 & 1) != 0)))) {
                    const r2 = add64(s0, 1, 0);
                    s0 = r2.v;
                    s1 +%= r2.c;
                }
                exp += 1;
            } else if (rbZero) {
                s0 &= ~@as(u64, 1); // a tie: the even neighbour
            }
        } else {
            const c0 = sub64(s0, q0, 0);
            s0 = c0.v;
            s1 = s1 -% q1 -% c0.c;
            if (rbZero) {
                const r1 = add64(s0, s0 & 1, 0); // halfway: the even one
                s0 = r1.v;
                s1 +%= r1.c;
            }
            const bw0 = sub64(tte.p10lo(33), s0, 0);
            const bw = sub64(tte.p10hi(33), s1, bw0.c).c;
            if (bw == 0) {
                // At most 10^33: a digit was lost to the scale.
                return d128_fma_rnd_ctxnull(x, y, a, Round.ROUND_TIES_TO_EVEN, null);
            }
        }
    } else {
        return d128_fma_rnd_ctxnull(x, y, a, Round.ROUND_TIES_TO_EVEN, null);
    }
    if (((s3 | s2) != 0) or (exp < -6176) or (exp > 6111)) {
        return d128_fma_rnd_ctxnull(x, y, a, Round.ROUND_TIES_TO_EVEN, null);
    }
    const bw0 = sub64(s0, tte.p10lo(34), 0);
    const bw = sub64(s1, tte.p10hi(34), bw0.c).c;
    if (bw == 0) {
        return d128_fma_rnd_ctxnull(x, y, a, Round.ROUND_TIES_TO_EVEN, null);
    }
    return D128.new(@bitCast(s0), (exp << 50) | sign | @as(i64, @bitCast(s1)));
}
pub fn d128_fma_rnd(x: D128, y: D128, a: D128, rnd: Round) D128 {
    return d128_fma_rnd_ctxnull(x, y, a, rnd, null);
}
pub fn d128_fma_ctx(x: D128, y: D128, a: D128, ctx: *Context) D128 {
    return d128_fma_rnd_ctxnull(x, y, a, ctx.round, ctx);
}

fn fmaSlow_rnd_ctxnull(x: D128, y: D128, av: D128, prod: U256, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isNaN(x) or d.d128_isNaN(y) or d.d128_isNaN(av)) {
        return fmaNanOperand_ctxnull(x, y, av, ctxnull);
    }
    // a is INF (and not NaN).
    if (d.d128_isInfinite(av)) {
        if ((d.d128_isZero(x) and d.d128_isInfinite(y)) or (d.d128_isInfinite(x) and d.d128_isZero(y))) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .MUL_ZERO_BY_INFINITY, d.D128_QNAN0);
        }
        if (d.d128_isInfinite(x) or d.d128_isInfinite(y)) {
            const prodSign = d.d128_signFlag(x) != d.d128_signFlag(y);
            if (prodSign != d.d128_signFlag(av)) {
                return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .MAGNITUDE_SUBTRACTION_OF_INFINITIES, d.D128_QNAN0);
            }
        }
        return av;
    }
    // a is FIN past this point.
    if ((d.d128_isZero(x) and d.d128_isInfinite(y)) or (d.d128_isInfinite(x) and d.d128_isZero(y))) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .MUL_ZERO_BY_INFINITY, d.D128_QNAN0);
    }
    if (d.d128_isZero(x) or d.d128_isZero(y)) {
        return fmaZeroProd_ctxnull(x, y, av, rounding, ctxnull);
    }
    if (d.d128_isInfinite(x) or d.d128_isInfinite(y)) {
        const prodSign = d.d128_signFlag(x) != d.d128_signFlag(y);
        return fmaInfProdCtx(prodSign, av);
    }
    // x, y both FNZ; a is FIN.
    const prodSign = d.d128_signFlag(x) != d.d128_signFlag(y);
    const prodQ = d.d128_qExp(x) + d.d128_qExp(y);
    if (d.d128_isZero(av)) {
        return fmaFnzFnzZer_ctxnull(prodSign, prodQ, prod, av, rounding, ctxnull);
    }
    const zeroSign = (rounding.code == Round.ROUND_TOWARD_NEGATIVE.code);
    const aCoeff128 = d.d128_u128(av);
    const aCoeff = U256.new(aCoeff128.dw0(), aCoeff128.dw1(), 0, 0);
    return addWideAndFinalize_rnd_ctxnull(prodSign, prodQ, prod, d.d128_signFlag(av), d.d128_qExp(av), aCoeff, zeroSign, rounding, ctxnull);
}

/// NaN propagation across three operands. sNaN priority: if any operand is
/// sNaN, signal invalid-op and pick an sNaN to quiet; otherwise pick the
/// first qNaN in (x, y, a) order. IEEE 754 also requires invalid-op to be
/// raised if the product would have been 0*INF, even when a NaN is being
/// propagated.
fn fmaNanOperand_ctxnull(x: D128, y: D128, a: D128, ctxnull: ?*Context) D128 {
    const hasSNAN = d.d128_isSignaling(x) or d.d128_isSignaling(y) or d.d128_isSignaling(a);

    var pickedNaN: D128 = undefined;
    if (hasSNAN) {
        pickedNaN = if (d.d128_isSignaling(x)) x else if (d.d128_isSignaling(y)) y else a;
    } else {
        pickedNaN = if (d.d128_isNaN(x)) x else if (d.d128_isNaN(y)) y else a;
    }

    const quieted = d.d128_quieted(pickedNaN);

    if (hasSNAN) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .SNAN_OPERAND, quieted);
    }
    const aIsTheOnlyNaN = !d.d128_isNaN(x) and !d.d128_isNaN(y) and d.d128_isNaN(a);
    if (aIsTheOnlyNaN) {
        if ((d.d128_isZero(x) and d.d128_isInfinite(y)) or (d.d128_isInfinite(x) and d.d128_isZero(y))) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .MUL_ZERO_BY_INFINITY, quieted);
        }
    }
    return quieted;
}

/// Product is zero (x or y is ZER, both finite). a is FIN. Determine the
/// signed-zero or scaled-FNZ result per IEEE 754.
fn fmaZeroProd_ctxnull(x: D128, y: D128, a: D128, rounding: Round, ctxnull: ?*Context) D128 {
    _ = ctxnull;
    const prodSign = d.d128_signFlag(x) != d.d128_signFlag(y);
    const prodQ = d.d128_qExp(x) + d.d128_qExp(y);

    if (d.d128_isZero(a)) {
        const fmaSign = if (prodSign == d.d128_signFlag(a)) prodSign else (rounding.code == Round.ROUND_TOWARD_NEGATIVE.code);
        return d.d128_zero(fmaSign, imin(prodQ, d.d128_qExp(a)));
    }
    if (prodQ < d.d128_qExp(a)) {
        return add.preferMinimumQExp_exact(a, prodQ);
    }
    return a;
}

/// Product is infinite. a is FIN. The product dominates; result is the
/// signed infinity.
fn fmaInfProdCtx(infSign: bool, a: D128) D128 {
    verify(!d.d128_isNaN(a) and d.d128_isFinite(a), "");
    return d.d128_infinity(infSign);
}

/// FNZ * FNZ + (signed zero). Result equals the product with preferred-
/// exponent rule: result qExp = min(prodQ, aQ) when achievable.
fn fmaFnzFnzZer_ctxnull(prodSign: bool, prodQ: i64, prod: U256, av: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const productD128 = finalize.finalize_256_ctxnull(prodSign, prodQ, prod, residue.RESIDUE_EXACT, rounding, ctxnull);
    if (d.d128_isFinite(productD128) and !d.d128_isZero(productD128)) {
        return add.preferMinimumQExp_exact(productD128, d.d128_qExp(av));
    }
    return productD128;
}

// FMA_EXACT_ALIGN_DIGITS is how far the larger-exponent operand may be scaled up so
// that alignment is exact. If scaling m by the whole exponent gap keeps it within
// this many digits, m is scaled all the way, nothing is shifted off n, and
// finalize_256 does the one and only divide. Any bound up to 76 is correct (both
// aligned operands are then below 10^76, so their sum is below 2*10^76 < 2^256);
// 69 covers the product's 68 digits plus one, and measured the same as 71.
// Past it, m is scaled only toward the 34-digit result precision and n is shifted
// right with a residue, which keeps the far-addend case on finalize's 128-bit path.
const FMA_EXACT_ALIGN_DIGITS: i64 = 69;

fn addWideAndFinalize_rnd_ctxnull(prodSign: bool, prodQ: i64, prodCoeff: U256, aSign: bool, aQ: i64, aCoeff: U256, zeroSign: bool, rounding: Round, ctxnull: ?*Context) D128 {
    var mSign: bool = undefined;
    var nSign: bool = undefined;
    var mQ: i64 = undefined;
    var nQ: i64 = undefined;
    var mCoeff: U256 = undefined;
    var nCoeff: U256 = undefined;
    if (prodQ >= aQ) {
        mSign = prodSign;
        mQ = prodQ;
        mCoeff = prodCoeff;
        nSign = aSign;
        nQ = aQ;
        nCoeff = aCoeff;
    } else {
        mSign = aSign;
        mQ = aQ;
        mCoeff = aCoeff;
        nSign = prodSign;
        nQ = prodQ;
        nCoeff = prodCoeff;
    }

    if (mSign == nSign) {
        return addWideAndFinalizeLikeSign_rnd_ctxnull(mSign, mQ, mCoeff, nQ, nCoeff, rounding, ctxnull);
    }
    return addWideAndFinalizeUnlikeSign_rnd_ctxnull(mSign, mQ, mCoeff, nSign, nQ, nCoeff, zeroSign, rounding, ctxnull);
}

/// Like-sign path. Result magnitude is |m| + |n| >= |m|.
/// shiftLeft cap = max(0, targetDigits - m.digitLen()). Truncated bits of n
/// are at most half an ULP at qAlign, absorbed by residue.
fn addWideAndFinalizeLikeSign_rnd_ctxnull(sign: bool, mQ: i64, mCoeff: U256, nQ: i64, nCoeff: U256, rounding: Round, ctxnull: ?*Context) D128 {
    const qDelta = mQ - nQ;
    verify(qDelta >= 0, "");
    const mDigitLen = calc.digitLen_int_256(mCoeff.dw0(), mCoeff.dw1(), mCoeff.dw2(), mCoeff.dw3());
    var shiftLeft = qDelta;
    if (qDelta > FMA_EXACT_ALIGN_DIGITS - mDigitLen) {
        shiftLeft = imin(qDelta, imax(0, 34 - mDigitLen));
    }

    const mAligned = if (shiftLeft == 0) mCoeff else mul_pow10.mulPow10_256_256(mCoeff.dw0(), mCoeff.dw1(), mCoeff.dw2(), mCoeff.dw3(), shiftLeft);
    const qAlign = mQ - shiftLeft;
    const gap = qAlign - nQ;
    verify(gap >= 0, "");

    const qr = div_pow10.div_256_pow10_checked_q256res(nCoeff, gap);
    const nAligned = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
    const coeffSum = addsub256.add_256_256x256(mAligned.dw0(), mAligned.dw1(), mAligned.dw2(), mAligned.dw3(), nAligned.dw0(), nAligned.dw1(), nAligned.dw2(), nAligned.dw3());
    return finalize.finalize_256_ctxnull(sign, qAlign, coeffSum, qr.residue, rounding, ctxnull);
}

fn addWideAndFinalizeUnlikeSign_rnd_ctxnull(mSign: bool, mQ: i64, mCoeff: U256, nSign: bool, nQ: i64, nCoeff: U256, zeroSign: bool, rounding: Round, ctxnull: ?*Context) D128 {
    const qDelta = mQ - nQ;
    verify(qDelta >= 0, "");
    const mDigitLen = calc.digitLen_int_256(mCoeff.dw0(), mCoeff.dw1(), mCoeff.dw2(), mCoeff.dw3());
    var shiftLeft = qDelta;
    if (qDelta > FMA_EXACT_ALIGN_DIGITS - mDigitLen) {
        const nDigitLen = calc.digitLen_int_256(nCoeff.dw0(), nCoeff.dw1(), nCoeff.dw2(), nCoeff.dw3());
        const maxCancellation = imin(mDigitLen, nDigitLen);
        const guardDigit: i64 = 1;
        shiftLeft = imin(qDelta, imax(0, 34 + maxCancellation + guardDigit - mDigitLen));
    }

    const mAligned = if (shiftLeft == 0) mCoeff else mul_pow10.mulPow10_256_256(mCoeff.dw0(), mCoeff.dw1(), mCoeff.dw2(), mCoeff.dw3(), shiftLeft);
    const qAlign = mQ - shiftLeft;
    const gap = qAlign - nQ;
    verify(gap >= 0, "");

    const qr = div_pow10.div_256_pow10_checked_q256res(nCoeff, gap);
    const nAligned = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
    const res = qr.residue;

    const ds = addsub256.subAbs_d256swap_256x256(mAligned.dw0(), mAligned.dw1(), mAligned.dw2(), mAligned.dw3(), nAligned.dw0(), nAligned.dw1(), nAligned.dw2(), nAligned.dw3());
    const diff = U256.new(ds.diffDw0, ds.diffDw1, ds.diffDw2, ds.diffDw3);
    if ((diff.v == 0) and (res == residue.RESIDUE_EXACT)) {
        return d.d128_zero(zeroSign, qAlign);
    }
    if (ds.swap) {
        return finalize.finalize_256_ctxnull(nSign, qAlign, diff, res, rounding, ctxnull);
    }
    if (res == residue.RESIDUE_EXACT) {
        return finalize.finalize_256_ctxnull(mSign, qAlign, diff, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    const diffMinus1 = addsub256.sub_256_256x256(diff.dw0(), diff.dw1(), diff.dw2(), diff.dw3(), 1, 0, 0, 0);
    return finalize.finalize_256_ctxnull(mSign, qAlign, diffMinus1, residue.residueSubtractionInverse(res), rounding, ctxnull);
}

// FMA value/flags coverage — single-rounding correctness, exact cancellation,
// the 0*inf / inf+(-inf) invalid dispatch, and the wide-product single-rounding
// path — is reconciled by the shared Rosetta corpus (dectest dqFMA + native
// fma / fma2). No standalone tuples here.
