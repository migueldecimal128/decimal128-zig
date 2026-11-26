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

pub inline fn d128_multiply_tte(x: D128, y: D128) D128 {
    return d128_multiply_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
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
    if ((allHiBits == 0) and (prodQExp >= -6176) and (prodQExp <= 6111)) {
        const prodSignFlag = d.d128_signFlag(x) != d.d128_signFlag(y);
        const prod = mul_128_64x64(x.ubdLo64, y.ubdLo64);
        if (ushr_64_64(prod.dw1(), 48) == 0) {
            return D128.from_sign_qexp_coeff(prodSignFlag, prodQExp, prod);
        }
    }
    return d128_multiply_slow_rnd_ctxnull(x, y, rounding, ctxnull);
}

// Slow entry: the wide 128*128->256 product (with its own fits-in-112
// early-out before finalize), plus the zero and non-finite cases. Kept out of
// line so the fast entry stays small; square's fast entry also tail-calls
// it.
pub noinline fn d128_multiply_slow_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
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
    if (d.bothFinite(x, y)) {
        // Reuse the product computed above (no recompute) and round.
        return finalize.finalize_256_ctxnull(prodSignFlag, prodQExp, prod, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    verify(d.d128_isINF(x) or d.d128_isINF(y), "");
    if ((d.d128_isINF(x) and d.d128_isZER(y)) or (d.d128_isINF(y) and d.d128_isZER(x))) {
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
    if ((allHiBits == 0) and (prodQExp >= -6176) and (prodQExp <= 6111)) {
        const prod = mul_128_64x64(x.ubdLo64, x.ubdLo64);
        if (ushr_64_64(prod.dw1(), 48) == 0) {
            return D128.from_sign_qexp_coeff(false, prodQExp, prod); // a square is non-negative
        }
    }
    return d128_multiply_slow_rnd_ctxnull(x, x, rounding, ctxnull);
}
