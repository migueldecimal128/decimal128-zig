//! logB / scaleB / sameQuantum / quantum, and the quantize family (the sole
//! rounding op here, with the _tte/_rnd/_ctx/_rnd_ctxnull rungs).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const finalize = @import("finalize.zig");
const div_pow10 = @import("div_pow10.zig");
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const arith = @import("../primitive/u128_arith.zig");

const INT64_MIN: i64 = std.math.minInt(i64);

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}
inline fn imax(a: i64, b: i64) i64 {
    return if (a > b) a else b;
}

pub fn d128_logB_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    if (d.d128_isZER(x)) {
        return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, true);
    }
    if (d.d128_isFNZ(x)) {
        return D128.from_value(d.d128_sciExp(x));
    }
    if (d.d128_isINF(x)) {
        return d.D128_POS_INFINITY;
    }
    return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
}

pub fn d128_scaleB_ctxnull(x: D128, pow10Delta: i64, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        const pow10DeltaCapped = imax(imin(pow10Delta, 100000), -100000);
        const qNew = d.d128_qExp(x) + pow10DeltaCapped;
        const rounding: Round = if (ctxnull) |c| c.round else Round.ROUND_TIES_TO_EVEN;
        return finalize.finalize_128_ctxnull(d.d128_signFlag(x), qNew, d.d128_u128(x), residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    if (d.d128_isINF(x)) {
        return x;
    }
    return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
}

pub fn d128_isSameQuantum(x: D128, other: D128) bool {
    if (d.d128_isFIN(x)) {
        return d.d128_isFIN(other) and (d.d128_qExp(x) == d.d128_qExp(other));
    }
    if (d.d128_isINF(x)) {
        return d.d128_isINF(other);
    }
    return d.d128_isNAN(other);
}

pub fn d128_quantumInt_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    if (d.d128_isFIN(x)) {
        return d.d128_qExp(x);
    }
    _ = ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .QUANTUM_OF_NON_FINITE, x);
    return INT64_MIN;
}

pub fn d128_quantize_tte(x: D128, y: D128) D128 {
    return d128_quantize_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_quantize_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_quantize_rnd_ctxnull(x, y, rnd, null);
}
pub fn d128_quantize_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_quantize_rnd_ctxnull(x, y, ctx.round, ctx);
}

pub fn d128_quantize_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    const xInf = d.d128_isINF(x);
    const yInf = d.d128_isINF(y);
    if (xInf or yInf) {
        if (xInf and yInf) {
            return d.d128_infinity(d.d128_signFlag(x));
        }
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .QUANTIZE_EXACTLY_ONE_OPERAND_IS_INFINITE);
    }

    const sign = d.d128_signFlag(x);
    const qTarget = d.d128_qExp(y);
    const coeff = d.d128_u128(x);

    if (arith.isZero_bool_128(coeff.dw0(), coeff.dw1())) {
        return d.d128_zero(sign, qTarget);
    }

    const delta = d.d128_qExp(x) - qTarget;
    if (delta == 0) {
        return x;
    }
    if (delta > 0) {
        if (calc.digitLen_int_128(coeff.dw0(), coeff.dw1()) + delta > 34) {
            return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .QUANTIZE_RESULT_WOULD_EXCEED_PRECISION);
        }
        const scaled = mulPow10_128_128(coeff.dw0(), coeff.dw1(), delta);
        return finalize.finalize_128_ctxnull(sign, qTarget, scaled, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    const qr = div_pow10.div_128_pow10_checked_q128res(coeff, -delta);
    const reduced = arith.fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1);
    return finalize.finalize_128_ctxnull(sign, qTarget, reduced, qr.residue, rounding, ctxnull);
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

fn eq(dd: D128, sign: bool, qExp: i64, coeff: u128) bool {
    return (d.d128_isNegative(dd) == sign) and (d.d128_qExp(dd) == qExp) and (d.d128_u128(dd).v == coeff);
}

test "logB and scaleB" {
    // logB(1000) = 3.
    try expect(eq(d128_logB_ctxnull(d.decimalFNZ_64x64(false, 0, 1000, 0), null), false, 0, 3));
    // scaleB(1.5, 2) = 150.
    try expect(eq(d128_scaleB_ctxnull(d.decimalFNZ_64x64(false, -1, 15, 0), 2, null), false, 1, 15));
    // logB(0) = -inf + divByZero.
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    try expect(d.d128_isINF(d128_logB_ctxnull(d.d128_zero(false, 0), &ctx)) and ctx.isSet(.DIVISION_BY_ZERO));
}

test "quantize matches y's exponent" {
    // quantize(2.3456, 0.01) → 2.35 (round half-even), qExp -2.
    const r = d128_quantize_tte(d.decimalFNZ_64x64(false, -4, 23456, 0), d.decimalFNZ_64x64(false, -2, 1, 0));
    try expect(eq(r, false, -2, 235));
    // quantize(5, 0.001) → 5.000, qExp -3.
    const s = d128_quantize_tte(d.decimalFNZ_64x64(false, 0, 5, 0), d.decimalFNZ_64x64(false, -3, 1, 0));
    try expect(eq(s, false, -3, 5000));
    // sameQuantum.
    try expect(d128_isSameQuantum(d.decimalFNZ_64x64(false, -2, 1, 0), d.decimalFNZ_64x64(false, -2, 999, 0)));
    try expect(!d128_isSameQuantum(d.decimalFNZ_64x64(false, -2, 1, 0), d.decimalFNZ_64x64(false, -1, 1, 0)));
}

test "quantize overflow-precision is invalid" {
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    // quantize(10^34-scale into a finer quantum that exceeds 34 digits) → NaN.
    const big = d.decimalFNZ_128(false, 5, @import("../primitive/u128.zig").U128{ .v = std.math.pow(u128, 10, 34) - 1 });
    const r = d128_quantize_ctx(big, d.decimalFNZ_64x64(false, 0, 1, 0), &ctx);
    try expect(d.d128_isQNAN(r) and ctx.isSet(.INVALID_OPERATION));
}
