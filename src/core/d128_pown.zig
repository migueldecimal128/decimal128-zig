//! IEEE 754-2019 §9.2 pown (integer power): left-to-right binary exponentiation
//! in the 38-digit D38 domain with a single final round, plus exact fast paths
//! for n in {0,1,2}, |x| in {1,10}, and the special classes.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const d38mod = @import("d38.zig");
const D38 = d38mod.D38;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const finalize = @import("finalize.zig");
const compare = @import("d128_arith_compare.zig");
const divmod = @import("d128_arith_div.zig");
const mul = @import("d128_arith_mul.zig");
const tables = @import("../primitive/primitive_tables.zig");
const clz_int_64 = @import("../primitive/tier0.zig").clz_int_64;
const verify = @import("../verify.zig").verify;

const POWN_QEXP_OVER: i64 = 6200;
const POWN_QEXP_UNDER: i64 = -6250;

fn pownINF(x: D128, n: i64) D128 {
    const resultSign = d.d128_signFlag(x) and ((n & 1) != 0);
    if (n > 0) return d.d128_infinity(resultSign);
    if (n < 0) return d.d128_zero(resultSign, 0);
    return d.d128_fromInt64(1);
}

fn pownZER(x: D128, n: i64, ctxnull: ?*Context) D128 {
    const resultSign = d.d128_signFlag(x) and ((n & 1) != 0);
    if (n > 0) {
        const pClamp: i64 = if (n < 9999) n else 9999;
        return d.d128_zero(resultSign, d.d128_qExp(x) * pClamp);
    }
    if (n < 0) {
        return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, resultSign);
    }
    return d.d128_fromInt64(1);
}

// ±1 carrying quantum exponent qExp (in [−33, 0]); coefficient is 10^(−qExp).
fn oneWithQExp(sign: bool, qExp: i64) D128 {
    return D128.from_sign_qexp_coeff(sign, qExp, tables.pow10U128(-qExp));
}

fn tenPowN(sign: bool, n: i64, preferredQExp: i64, rounding: Round, ctxnull: ?*Context) D128 {
    const coeffExp = n - preferredQExp;
    if ((coeffExp <= 0) or (coeffExp > 33)) {
        return finalize.finalize_128_ctxnull(sign, n, tables.pow10U128(0), residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    return finalize.finalize_128_ctxnull(sign, preferredQExp, tables.pow10U128(coeffExp), residue.RESIDUE_EXACT, rounding, ctxnull);
}

fn pownFNZ_powGE3(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    verify(n >= 3, "");
    const resultSign = d.d128_signFlag(x) and ((n & 1) != 0);
    const m = d38mod.d38_fromSignQExp_64x64(d.d128_signFlag(x), d.d128_qExp(x), x.ubdLo64, d.d128_hi49(x));
    var z = m;
    var bit: i64 = @as(i64, 1) << @intCast(62 - clz_int_64(n));
    while (bit != 0) {
        z = d38mod.d38_square(z);
        if ((n & bit) != 0) {
            z = d38mod.d38_multiply(z, m);
        }
        if (d38mod.d38_qExp(z) > POWN_QEXP_OVER) {
            return finalize.finalizeOverflow_ctxnull(resultSign, rounding, ctxnull);
        }
        if (d38mod.d38_qExp(z) < POWN_QEXP_UNDER) {
            return finalize.finalizeUnderflowFullySwamped(resultSign, rounding, ctxnull);
        }
        bit = bit >> 1;
    }
    return finalize.finalize_128_ctxnull(d38mod.d38_signFlag(z), d38mod.d38_qExp(z), d38mod.d38_u128(z), residue.RESIDUE_EXACT, rounding, ctxnull);
}

fn pownFNZ(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (n == 0) return d.d128_fromInt64(1);
    if (n == 1) return x;
    if (n == 2) return mul.d128_square_rnd_ctxnull(x, rounding, ctxnull);

    const negative = d.d128_signFlag(x) and ((n & 1) != 0);

    // |x| == 1: ±1 carrying the preferred exponent n·Q(x), clamped to [−33, 0].
    if (compare.cmpMagFnzFnz(x, d.d128_fromInt64(1)) == 0) {
        const prod = n * d.d128_qExp(x);
        var clamped: i64 = if (prod < 0) prod else 0;
        if (clamped < -33) clamped = -33;
        return oneWithQExp(negative, clamped);
    }

    // |x| == 10: an exact power of ten.
    if (compare.cmpMagFnzFnz(x, d.d128_fromInt64(10)) == 0) {
        if (n > 6144) return finalize.finalizeOverflow_ctxnull(negative, rounding, ctxnull);
        if (n < -6176) return finalize.finalizeUnderflowFullySwamped(negative, rounding, ctxnull);
        const preferredQExpLong = n * d.d128_qExp(x);
        var minPreferredQExp = n - 33;
        if (minPreferredQExp < -32) minPreferredQExp = -32;
        if (minPreferredQExp > 0) minPreferredQExp = 0;
        const preferredQExp = if (preferredQExpLong > minPreferredQExp) preferredQExpLong else minPreferredQExp;
        return tenPowN(negative, n, preferredQExp, rounding, ctxnull);
    }

    if (n < 0) {
        const absPow = -n;
        const estimatedResultExp = d.d128_sciExp(x) * absPow;
        if (estimatedResultExp < 6100) {
            const raised = pownFNZ(x, absPow, rounding, ctxnull);
            return divmod.d128_divide_rnd_ctxnull(d.d128_fromInt64(1), raised, rounding, ctxnull);
        }
        const reciprocal = divmod.d128_divide_rnd_ctxnull(d.d128_fromInt64(1), x, rounding, ctxnull);
        return pownFNZ(reciprocal, absPow, rounding, ctxnull);
    }

    return pownFNZ_powGE3(x, n, rounding, ctxnull);
}

pub fn d128_pown_rnd_ctxnull(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            return pownZER(x, n, ctxnull);
        }
        return pownFNZ(x, n, rounding, ctxnull);
    }
    if (d.d128_isNAN(x)) {
        if (n == 0 and d.d128_isQNAN(x)) {
            return d.d128_fromInt64(1);
        }
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    return pownINF(x, n);
}

pub fn d128_pown_tte(x: D128, n: i64) D128 {
    return d128_pown_rnd_ctxnull(x, n, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_pown_rnd(x: D128, n: i64, rnd: Round) D128 {
    return d128_pown_rnd_ctxnull(x, n, rnd, null);
}
pub fn d128_pown_ctx(x: D128, n: i64, ctx: *Context) D128 {
    return d128_pown_rnd_ctxnull(x, n, ctx.round, ctx);
}

// MARK: - Tests

const expect = std.testing.expect;

fn eq(dd: D128, sign: bool, coeff: u128) bool {
    return (d.d128_isNegative(dd) == sign) and (d.d128_u128(dd).v == coeff);
}

test "pown exact integer powers" {
    // 2^10 = 1024, 3^4 = 81, (-2)^3 = -8.
    try expect(d.d128_u128(d128_pown_tte(d.decimalFNZ_64x64(false, 0, 2, 0), 10)).v == 1024);
    try expect(d.d128_u128(d128_pown_tte(d.decimalFNZ_64x64(false, 0, 3, 0), 4)).v == 81);
    try expect(eq(d128_pown_tte(d.decimalFNZ_64x64(true, 0, 2, 0), 3), true, 8));
    // x^0 = 1, x^1 = x, x^2 = square.
    try expect(d.d128_u128(d128_pown_tte(d.decimalFNZ_64x64(false, 0, 5, 0), 0)).v == 1);
    try expect(d.d128_u128(d128_pown_tte(d.decimalFNZ_64x64(false, 0, 7, 0), 2)).v == 49);
}

test "pown negatives, tens, and specials" {
    // 2^-2 = 0.25.
    const q = d128_pown_tte(d.decimalFNZ_64x64(false, 0, 2, 0), -2);
    try expect(d.d128_u128(q).v == 25 and d.d128_qExp(q) == -2);
    // 10^5 = 100000 (exact power of ten path).
    try expect(d.d128_sciExp(d128_pown_tte(d.decimalFNZ_64x64(false, 0, 10, 0), 5)) == 5);
    // 0^3 = 0, 0^-1 = +inf (divByZero).
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    try expect(d.d128_isZER(d128_pown_tte(d.d128_zero(false, 0), 3)));
    try expect(d.d128_isINF(d128_pown_ctx(d.d128_zero(false, 0), -1, &ctx)) and ctx.isSet(.DIVISION_BY_ZERO));
    // inf^2 = inf, inf^0 = 1.
    try expect(d.d128_isINF(d128_pown_tte(d.D128_POS_INFINITY, 2)));
    try expect(d.d128_u128(d128_pown_tte(d.D128_POS_INFINITY, 0)).v == 1);
}
