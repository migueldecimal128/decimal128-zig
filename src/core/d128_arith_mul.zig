// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754 multiply and square. `d128_multiply_rnd_ctxnull` is the general body; the
//! `_tte` (bare), `_rnd`, and `_ctx` forms are thin specializations of it (rounding/ctx
//! folded in). Fast/slow split (as in add): the fast entry carries the cheap 64x64
//! compact-product guard inline and tail-calls the slow entry
//! `d128_multiply_slow_rnd_ctxnull` for every other case. The slow entry does the full
//! 128x128->256 product (with its own fits-in-112 early-out before finalize), plus the
//! FNZ and non-finite cases. Square's fast entry carries an x^2-specialized guard and
//! tail-calls the same slow entry.
//!
//! In Zig: the fast entry is an inline fn, so it collapses into the caller; the slow
//! entry is noinline.

const std = @import("std");
const tables = @import("../primitive/primitive_tables.zig");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const finalize = @import("finalize.zig");
const U128 = @import("../primitive/u128.zig").U128;
const mul_256_128x128 = @import("../primitive/u256_mul.zig").mul_256_128x128;
const mul_128_64x64 = @import("../primitive/u128_arith.zig").mul_128_64x64;
const ushr_64_64 = @import("../primitive/tier0.zig").ushr_64_64;
const verify = @import("../verify.zig").verify;
const tte = @import("finalize_tte.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");
const mul64 = tte.mul64;
const add64 = tte.add64;
const sub64 = tte.sub64;

/// The ties-to-even multiply without a context. The compact product (both coefficients
/// one word, the 64x64 product below 2^112, the exponent sum in [-4096, 4095]) is three
/// tests folded into one, without a branch, with the sign XORed in place; everything
/// else goes to d128_multiply_slow_tte. Go writes both into one frame; Zig keeps the
/// compact product inline in the caller, as its other fast entries do
/// (GoUbdKernelGapWorkOrder.md L1, C's measurement). One result variable, one return
/// (see D128).
pub inline fn d128_multiply_tte(x: D128, y: D128) D128 {
    const prod = mul_128_64x64(x.ubdLo64, y.ubdLo64);
    const prodQExp = d.d128_qExp(x) + d.d128_qExp(y);
    const hiBits = @as(u64, @bitCast(x.ubdHi64 | y.ubdHi64)) << 15;
    var z: D128 = undefined;
    if ((hiBits | (@as(u64, @bitCast(prod.dw1())) >> 48) | (@as(u64, @bitCast(prodQExp +% 4096)) >> 13)) == 0) {
        // The sign is the XOR of the operands' sign bits (bit 49), taken in place.
        z = D128.new(prod.dw0(), (prodQExp << 50) | ((x.ubdHi64 ^ y.ubdHi64) & (1 << 49)) | prod.dw1());
    } else {
        z = d128_multiply_slow_tte(x, y);
    }
    return z;
}

/// d128_multiply_slow_tte is the ties-to-even multiply without a context past the
/// compact product (d128_multiply_tte), in one frame: the 128x128 product and its
/// rounding. The general rounding (finalize_256_ctxnull: a digit count, a reciprocal
/// division that classifies the discarded digits as a residue, then roundAndPack)
/// serves every rounding mode and the context flags; ties to even without a context
/// needs neither. Half of the divisor is added first, so the rounded quotient is the
/// truncated one, and a tie is exactly a zero remainder, whose quotient is made even.
/// Anything that is not a plain finite result in range (a special operand, an exponent
/// that overflows or reaches the subnormal range) goes to
/// d128_multiply_slow_rnd_ctxnull, which gives the same value there and handles those.
/// GoUbdKernelGapWorkOrder.md L1.
pub noinline fn d128_multiply_slow_tte(x: D128, y: D128) callconv(.c) D128 {
    if (!d.d128_bothFinite(x, y)) {
        return d128_multiply_slow_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
    }
    const signBit = (x.ubdHi64 ^ y.ubdHi64) & (1 << 49); // the product's sign, at bit 49
    const qExp = d.d128_qExp(x) + d.d128_qExp(y); // the product's exponent

    // The product, four words.
    const x0: u64 = @bitCast(x.ubdLo64);
    const x1: u64 = @bitCast(d.d128_hi49(x));
    const y0: u64 = @bitCast(y.ubdLo64);
    const y1: u64 = @bitCast(d.d128_hi49(y));
    const m00 = mul64(x0, y0);
    const m01 = mul64(x0, y1);
    const m10 = mul64(x1, y0);
    const m11 = mul64(x1, y1);
    var p0 = m00.lo;
    const s1a = add64(m00.hi, m01.lo, 0);
    const s1b = add64(s1a.v, m10.lo, 0);
    const s2a = add64(m01.hi, m10.hi, s1a.c);
    const s2b = add64(s2a.v, m11.lo, s1b.c);
    var p1 = s1b.v;
    var p2 = s2b.v;
    var p3 = m11.hi +% s2a.c +% s2b.c;

    // The digits of p, by the bit length and a borrow compare.
    const j = tte.digitLen_u256(p0, p1, p2, p3) - 34;
    if (j <= 0) {
        // Fewer than 35 digits: exact.
        if ((qExp < -6176) or (qExp > 6111)) {
            return d128_multiply_slow_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
        }
        return D128.new(@bitCast(p0), (qExp << 50) | signBit | @as(i64, @bitCast(p1)));
    }
    if (qExp + j < -6176) {
        // The subnormal range removes more digits than the precision does.
        return d128_multiply_slow_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
    }

    // Biased by half of d = 10^j.
    const d0 = tte.p10lo(j);
    const d1 = tte.p10hi(j);
    const b0 = add64(p0, (d0 >> 1) | (d1 << 63), 0);
    const b1 = add64(p1, d1 >> 1, b0.c);
    const b2 = add64(p2, 0, b1.c);
    p0 = b0.v;
    p1 = b1.v;
    p2 = b2.v;
    p3 +%= b2.c;

    // a = floor(p / 2^s), below 2^127.
    const s = tables.recip10_128_s(j & 63);
    var w0 = p0;
    var w1 = p1;
    var w2 = p2;
    if (s >= 64) {
        w0 = p1;
        w1 = p2;
        w2 = p3;
    }
    const sh = s & 63;
    const a0 = tte.shr64(w0, sh) | tte.shl64(w1, 64 - sh);
    const a1 = tte.shr64(w1, sh) | tte.shl64(w2, 64 - sh);

    // qe = floor(a * m / 2^128).
    const m0 = tables.recip10_128_m((j << 1) & 127);
    const m1 = tables.recip10_128_m(((j << 1) | 1) & 127);
    const h00 = mul64(a0, m0);
    const h01 = mul64(a0, m1);
    const h10 = mul64(a1, m0);
    const h11 = mul64(a1, m1);
    const mid = add64(h00.hi, h01.lo, 0);
    const c2 = add64(mid.v, h10.lo, 0).c;
    const qa = add64(h01.hi, h10.hi, mid.c);
    const qb = add64(qa.v, h11.lo, c2);
    var q0 = qb.v;
    var q1 = h11.hi +% qa.c +% qb.c;

    // r = p - qe * d, exact in 128 bits; one correction when r >= d.
    const rp = mul64(q0, d0);
    const rh = rp.hi +% q0 *% d1 +% q1 *% d0;
    var rl = sub64(p0, rp.lo, 0);
    var rhh = sub64(p1, rh, rl.c);
    const lt0 = sub64(rl.v, d0, 0);
    const lt = sub64(rhh.v, d1, lt0.c).c;
    const ge = lt ^ 1; // 1 when r >= d
    const qc = add64(q0, ge, 0);
    q0 = qc.v;
    q1 +%= qc.c;
    rl = sub64(rl.v, d0 & (0 -% ge), 0);
    rhh = sub64(rhh.v, d1 & (0 -% ge), rl.c);
    if ((rl.v | rhh.v) == 0) {
        q0 &= ~@as(u64, 1); // a tie: the even neighbour
    }

    var exp = qExp + j;
    if ((q0 == tte.p10lo(34)) and (q1 == tte.p10hi(34))) {
        // Rounded up to 10^34: one digit too many.
        q0 = tte.p10lo(33);
        q1 = tte.p10hi(33);
        exp += 1;
    }
    if (exp > 6111) {
        return d128_multiply_slow_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
    }
    return D128.new(@bitCast(q0), (exp << 50) | signBit | @as(i64, @bitCast(q1)));
}

pub inline fn d128_multiply_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_multiply_rnd_ctxnull(x, y, rnd, null);
}

pub inline fn d128_multiply_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_multiply_rnd_ctxnull(x, y, ctx.round, ctx);
}

// Fast entry: both coefficients fit in 64 bits, the exponent sum is in range,
// and the 64*64 product fits in 112 bits (a canonical coefficient): returns
// directly, no rounding, no flags. Every other case tail-calls the out-of-line
// d128_multiply_slow_rnd_ctxnull.
pub inline fn d128_multiply_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    // The slow entry is noinline; this body is an inline fn, so it inlines via
    // _tte/_rnd/_ctx into the operator.
    // ubdHi64 is [ qExp:14 | sign:1 | coeffHi:49 ]; a 15-bit left shift drops
    // sign+qExp, so the OR is zero iff both coeffHi49 fields are zero (both
    // coefficients fit in 64 bits). Shift as unsigned via @bitCast (no mask).
    const allHiBits = @as(u64, @bitCast(x.ubdHi64 | y.ubdHi64)) << 15;
    const prodQExp = d.d128_qExp(x) + d.d128_qExp(y);
    // One result variable, one return (see D128).
    var z: D128 = undefined;
    out: {
        if ((allHiBits == 0) and (prodQExp >= -6176) and (prodQExp <= 6111)) {
            const prodSignFlag = d.d128_signFlag(x) != d.d128_signFlag(y);
            const prod = mul_128_64x64(x.ubdLo64, y.ubdLo64);
            if (ushr_64_64(prod.dw1(), 48) == 0) {
                z = D128.from_sign_qexp_coeff(prodSignFlag, prodQExp, prod);
                break :out;
            }
        }
        if (rounding.code == Round.ROUND_TIES_TO_EVEN.code and ctxnull == null) {
            // A caller whose rounding direction is a variable: ties to even without a
            // context takes d128_multiply_tte's wide product. The test above takes every
            // product d128_multiply_tte's own test does, so it need not be repeated.
            z = d128_multiply_slow_tte(x, y);
        } else if (rounding.code == Round.ROUND_05_UP.code) {
            // Checked here, not in the slow entry, so that entry stays as it was.
            z = d128_multiply05Up_ctxnull(x, y, ctxnull);
        } else {
            z = d128_multiply_slow_rnd_ctxnull(x, y, rounding, ctxnull);
        }
    }
    return z;
}

// Slow entry: the wide 128*128->256 product (with its own fits-in-112
// early-out before finalize), plus the zero and non-finite cases. Kept out of
// line so the fast entry stays small; square's fast entry also tail-calls
// it.
pub noinline fn d128_multiply_slow_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) callconv(.c) D128 {
    const xHi49 = d.d128_hi49(x);
    const yHi49 = d.d128_hi49(y);
    const prod = mul_256_128x128(x.ubdLo64, xHi49, y.ubdLo64, yHi49);
    const hi49Sum = xHi49 + yHi49;
    const prodQExp = d.d128_qExp(x) + d.d128_qExp(y);
    const prodSignFlag = d.d128_signFlag(x) != d.d128_signFlag(y);
    if ((ushr_64_64(hi49Sum, 48) == 0) and (prodQExp >= -6176) and (prodQExp <= 6111) and ((prod.dw3() | prod.dw2()) == 0) and (ushr_64_64(prod.dw1(), 48) == 0)) {
        // Secondary fast return: coefficients too wide for the 64×64 guard, but
        // the full product still fits in 112 bits canonical -> skip finalize.
        return D128.from_sign_qexp_coeff(prodSignFlag, prodQExp, U128{ .v = prod.lo() });
    }
    if (d.d128_bothFinite(x, y)) {
        // Reuse the product computed above (no recompute) and round.
        return finalize.finalize_256_ctxnull(prodSignFlag, prodQExp, prod, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    if (d.d128_isNaN(x) or d.d128_isNaN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    verify(d.d128_isInfinite(x) or d.d128_isInfinite(y), "");
    if ((d.d128_isInfinite(x) and d.d128_isZero(y)) or (d.d128_isInfinite(y) and d.d128_isZero(x))) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .MUL_ZERO_BY_INFINITY, d.D128_QNAN0);
    }
    return d.d128_infinity(prodSignFlag);
}

pub inline fn d128_square_tte(x: D128) D128 {
    return d128_square_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}

pub inline fn d128_square_rnd(x: D128, rnd: Round) D128 {
    return d128_square_rnd_ctxnull(x, rnd, null);
}

pub inline fn d128_square_ctx(x: D128, ctx: *Context) D128 {
    return d128_square_rnd_ctxnull(x, ctx.round, ctx);
}

// Square: x*x. The fast entry carries a square-specialized compact guard (one
// operand to check; the sign is always non-negative) and tail-calls the
// multiply slow entry for everything else.
pub inline fn d128_square_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    // See d128_multiply_rnd_ctxnull: the 15-bit left shift drops sign+qExp, so
    // this is zero iff x's coeffHi49 is zero (x fits in 64 bits).
    const allHiBits = @as(u64, @bitCast(x.ubdHi64)) << 15;
    const xQ = d.d128_qExp(x);
    const prodQExp = xQ + xQ;
    // One result variable, one return (see D128).
    var z: D128 = undefined;
    out: {
        if ((allHiBits == 0) and (prodQExp >= -6176) and (prodQExp <= 6111)) {
            const prod = mul_128_64x64(x.ubdLo64, x.ubdLo64);
            if (ushr_64_64(prod.dw1(), 48) == 0) {
                z = D128.from_sign_qexp_coeff(false, prodQExp, prod); // a square is non-negative
                break :out;
            }
        }
        if (rounding.code == Round.ROUND_05_UP.code) {
            // Checked here, not in the slow entry, so that entry stays as it was.
            z = d128_multiply05Up_ctxnull(x, x, ctxnull);
        } else {
            z = d128_multiply_slow_rnd_ctxnull(x, x, rounding, ctxnull);
        }
    }
    return z;
}

/// The round-05up route for multiply (round05_up.zig): toward zero, then fix the last
/// digit.
pub noinline fn d128_multiply05Up_ctxnull(x: D128, y: D128, ctxnull: ?*Context) callconv(.c) D128 {
    var local = Flags.new();
    var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
    const t = d128_multiply_slow_rnd_ctxnull(x, y, Round.ROUND_TOWARD_ZERO, &tz);
    return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
}
