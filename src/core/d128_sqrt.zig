//! IEEE 754 decimal128 square root (correctly rounded). Scales into a 76-digit
//! integer radicand, takes the exact floor root, rounds from the exact remainder,
//! then (for exact results only) reduces toward the GDAS ideal exponent floor(Q/2).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const finalize = @import("finalize.zig");
const stripmod = @import("d128_strip_trailing_zeros.zig");
const U128 = @import("../primitive/u128.zig").U128;
const U256 = @import("../primitive/u256.zig").U256;
const arith = @import("../primitive/u128_arith.zig");
const u256DivRem128 = @import("../primitive/u256_div.zig").u256DivRem128;
const u256_sqrt = @import("u256_sqrt.zig");
const verify = @import("../verify.zig").verify;

// True iff s is divisible by 10^4 (its 38-digit value reduces to <= 34 digits).
fn isMultipleOfPow10_4(s: U256) bool {
    const qr = u256DivRem128(s, U128{ .v = 10000 });
    return arith.isZero_bool_128(qr.remDw0, qr.remDw1);
}

fn sqrtMagnitudeFnz_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const f = u256_sqrt.sqrtFloorScaled(d.d128_u128(x), d.d128_qExp(x), d.d128_digitLen(x));
    const result = finalize.finalize_256_ctxnull(false, f.resultQExp, f.s, f.residue, rounding, ctxnull);

    // GDAS ideal exponent floor(Q/2): reduce toward it ONLY for exact results.
    const isExact = (f.residue == residue.RESIDUE_EXACT) and isMultipleOfPow10_4(f.s);
    if (isExact) {
        const maxToStrip = (d.d128_qExp(x) >> 1) - d.d128_qExp(result);
        if (maxToStrip > 0) {
            return stripmod.d128_stripTrailingZeros(result, maxToStrip);
        }
    }
    return result;
}

pub fn d128_sqrt_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            // squareRoot(±0) = ±0; exponent is the preferred floor(Q/2).
            return d.d128_zero(d.d128_signFlag(x), d.d128_qExp(x) >> 1);
        }
        if (d.d128_signFlag(x)) {
            return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .SQUARE_ROOT_OF_NEG_FINITE_NON_ZERO);
        }
        return sqrtMagnitudeFnz_ctxnull(x, rounding, ctxnull);
    }
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .SQUARE_ROOT_OF_NEG_INFINITY);
    }
    return d.D128_POS_INFINITY;
}

pub fn d128_sqrt_tte(x: D128) D128 {
    return d128_sqrt_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_sqrt_rnd(x: D128, rnd: Round) D128 {
    return d128_sqrt_rnd_ctxnull(x, rnd, null);
}
pub fn d128_sqrt_ctx(x: D128, ctx: *Context) D128 {
    return d128_sqrt_rnd_ctxnull(x, ctx.round, ctx);
}

const expect = std.testing.expect;

fn eq(dd: D128, sign: bool, qExp: i64, coeff: u128) bool {
    return (d.d128_isNegative(dd) == sign) and (d.d128_qExp(dd) == qExp) and (d.d128_u128(dd).v == coeff);
}

test "sqrt of perfect squares reduces to ideal exponent" {
    // sqrt(4) = 2.
    try expect(eq(d128_sqrt_tte(d.decimalFNZ_64x64(false, 0, 4, 0)), false, 0, 2));
    // sqrt(144) = 12.
    try expect(eq(d128_sqrt_tte(d.decimalFNZ_64x64(false, 0, 144, 0)), false, 0, 12));
    // sqrt(0) = 0.
    try expect(d.d128_isZER(d128_sqrt_tte(d.d128_zero(false, 0))));
}

test "sqrt special cases" {
    // sqrt(-1) = NaN (invalid).
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    try expect(d.d128_isQNAN(d128_sqrt_ctx(d.decimalFNZ_64x64(true, 0, 1, 0), &ctx)));
    try expect(ctx.isSet(.INVALID_OPERATION));
    // sqrt(+inf) = +inf.
    try expect(d.d128_isINF(d128_sqrt_tte(d.D128_POS_INFINITY)));
    // sqrt(NaN) = NaN.
    try expect(d.d128_isNAN(d128_sqrt_tte(d.D128_QNAN0)));
}

test "sqrt of 2 is correctly rounded to 34 digits" {
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    const r = d128_sqrt_ctx(d.decimalFNZ_64x64(false, 0, 2, 0), &ctx);
    // 1.414213562373095048801688724209698 (34 sig digits), inexact.
    try expect(d.d128_sciExp(r) == 0 and ctx.isSet(.INEXACT));
    try expect(d.d128_digitLen(r) == 34);
}
