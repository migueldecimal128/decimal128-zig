//! IEEE 754 decimal128 multiply / square. The _rnd_ctxnull body is general; the
//! _tte / _rnd / _ctx forms are thin specializations, with a 64×64 fast path.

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

pub fn d128_multiply_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const xHi49 = d.d128_hi49(x);
    const yHi49 = d.d128_hi49(y);
    const prod = mul_256_128x128(x.ubdLo64, xHi49, y.ubdLo64, yHi49);
    const hi49Sum = xHi49 + yHi49;
    const prodQExp = d.d128_qExp(x) + d.d128_qExp(y);
    const prodSignFlag = d.d128_signFlag(x) != d.d128_signFlag(y);
    if ((ushr_64_64(hi49Sum, 48) == 0) and (prodQExp >= -6176) and (prodQExp <= 6111) and ((prod.dw3() | prod.dw2()) == 0) and (ushr_64_64(prod.dw1(), 48) == 0)) {
        // Fast path: product fits in 112 bits, exponent in range.
        return D128.from_sign_qexp_coeff(prodSignFlag, prodQExp, U128{ .v = prod.lo() });
    }
    if (d.bothFinite(x, y)) {
        return mulFnzFnz_rnd_ctxnull(x, y, rounding, ctxnull);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    verify(d.d128_isINF(x) or d.d128_isINF(y), "");
    if ((d.d128_isINF(x) and d.d128_isZER(y)) or (d.d128_isINF(y) and d.d128_isZER(x))) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .MUL_ZERO_BY_INFINITY);
    }
    return d.d128_infinity(prodSignFlag);
}

pub fn d128_multiply_tte(x: D128, y: D128) D128 {
    const x128 = d.d128_u128(x);
    const y128 = d.d128_u128(y);
    const allHiBits = x128.dw1() | y128.dw1();
    const prodQExp = d.d128_qExp(x) + d.d128_qExp(y);
    if ((allHiBits == 0) and (prodQExp >= -6176) and (prodQExp <= 6111)) {
        const prodSignFlag = d.d128_signFlag(x) != d.d128_signFlag(y);
        const prod = mul_128_64x64(x128.dw0(), y128.dw0());
        if (ushr_64_64(prod.dw1(), 48) == 0) {
            return D128.from_sign_qexp_coeff(prodSignFlag, prodQExp, prod);
        }
    }
    return d128_multiply_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}

pub fn d128_multiply_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_multiply_rnd_ctxnull(x, y, rnd, null);
}

pub fn d128_multiply_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_multiply_rnd_ctxnull(x, y, ctx.round, ctx);
}

pub fn d128_square_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return d128_multiply_rnd_ctxnull(x, x, rounding, ctxnull);
}

pub fn d128_square_tte(x: D128) D128 {
    const x128 = d.d128_u128(x);
    const xQ = d.d128_qExp(x);
    const prodQExp = xQ + xQ;
    if ((x128.dw1() == 0) and (prodQExp >= -6176) and (prodQExp <= 6111)) {
        const prod = mul_128_64x64(x128.dw0(), x128.dw0());
        if (ushr_64_64(prod.dw1(), 48) == 0) {
            return D128.from_sign_qexp_coeff(false, prodQExp, prod); // a square is non-negative
        }
    }
    return d128_multiply_rnd_ctxnull(x, x, Round.ROUND_TIES_TO_EVEN, null);
}

pub fn d128_square_rnd(x: D128, rnd: Round) D128 {
    return d128_multiply_rnd_ctxnull(x, x, rnd, null);
}

pub fn d128_square_ctx(x: D128, ctx: *Context) D128 {
    return d128_multiply_rnd_ctxnull(x, x, ctx.round, ctx);
}

fn mulFnzFnz_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const prod = mul_256_128x128(x.ubdLo64, d.d128_hi49(x), y.ubdLo64, d.d128_hi49(y));
    const prodSign = d.d128_signFlag(x) != d.d128_signFlag(y);
    const prodQExp = d.d128_qExp(x) + d.d128_qExp(y);
    return finalize.finalize_256_ctxnull(prodSign, prodQExp, prod, residue.RESIDUE_EXACT, rounding, ctxnull);
}

// MARK: - Tests

const expect = std.testing.expect;

fn eq(dd: D128, sign: bool, qExp: i64, coeff: u128) bool {
    return (d.d128_isNegative(dd) == sign) and (d.d128_qExp(dd) == qExp) and (d.d128_u128(dd).v == coeff);
}

test "multiply fast path and sign" {
    // 6e2 * 7e-1 = 42e1.
    try expect(eq(d128_multiply_tte(d.decimalFNZ_64x64(false, 2, 6, 0), d.decimalFNZ_64x64(false, -1, 7, 0)), false, 1, 42));
    // -3 * 4 = -12.
    try expect(eq(d128_multiply_tte(d.decimalFNZ_64x64(true, 0, 3, 0), d.decimalFNZ_64x64(false, 0, 4, 0)), true, 0, 12));
}

test "multiply wide product rounds to 34 digits" {
    // (10^20) * (10^20) = 10^40 → 34-digit result 10^33 at qExp 7, exact.
    const big = d.decimalFNZ_128(false, 0, U128{ .v = std.math.pow(u128, 10, 20) });
    try expect(eq(d128_multiply_tte(big, big), false, 7, std.math.pow(u128, 10, 33)));
}

test "multiply special cases" {
    // inf * 0 = NaN (invalid).
    try expect(d.d128_isQNAN(d128_multiply_tte(d.D128_POS_INFINITY, d.d128_zero(false, 0))));
    // inf * 2 = inf.
    try expect(d.d128_isINF(d128_multiply_tte(d.D128_POS_INFINITY, d.decimalFNZ_64x64(false, 0, 2, 0))));
    // NaN * 2 = NaN.
    try expect(d.d128_isNAN(d128_multiply_tte(d.D128_QNAN0, d.decimalFNZ_64x64(false, 0, 2, 0))));
    // square is non-negative: (-3)^2 = 9.
    try expect(eq(d128_square_tte(d.decimalFNZ_64x64(true, 0, 3, 0)), false, 0, 9));
}
