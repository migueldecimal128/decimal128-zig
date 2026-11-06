//! rootn(x, n) = x^(1/n). Power-of-two |n| via repeated sqrt; otherwise
//! |x|^(1/n) through pow, with the sign restored for odd n.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const forMagnitude = @import("round.zig").forMagnitude;
const nc = @import("d128_non_computational.zig");
const divmod = @import("d128_arith_div.zig");
const sqrtmod = @import("d128_sqrt.zig");
const pow = @import("d128_pow.zig");
const tier0 = @import("../primitive/tier0.zig");
const verify = @import("../verify.zig").verify;

fn rootnFNZ(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    const nAbs: i64 = if (n < 0) -n else n;

    if (tier0.popcount_int_64(nAbs) == 1) {
        // |n| a power of two: sqrt applied `shifts` times.
        const shifts = tier0.ctz_int_64(nAbs);
        var z = x;
        var i: i64 = 0;
        while (i < shifts) : (i += 1) {
            z = if (i == shifts - 1) sqrtmod.d128_sqrt_rnd_ctxnull(z, rounding, ctxnull) else sqrtmod.d128_sqrt_tte(z);
        }
        if (n < 0) {
            z = divmod.d128_divide_rnd_ctxnull(d.d128_fromInt64(1), z, rounding, ctxnull);
        }
        return z;
    }

    // General case: |x|^(1/n), sign restored for odd n.
    const absX = nc.d128_abs(x);
    const nReciprocal = divmod.d128_divide_tte(d.d128_fromInt64(1), d.d128_fromInt64(n));
    const z = pow.d128_pow_rnd_ctxnull(absX, nReciprocal, forMagnitude(rounding, d.d128_signFlag(x)), ctxnull);
    return if (d.d128_signFlag(x)) nc.d128_negate(z) else z;
}

pub fn d128_rootn_rnd_ctxnull(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (n == 0) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .ROOTN_BAD_ARGS);
    }
    const xSign = d.d128_signFlag(x);
    const nIsOdd = (n & 1) != 0;

    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            const resultSign = nIsOdd and xSign;
            if (n < 0) {
                return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, resultSign);
            }
            return d.d128_zero(resultSign, 0);
        }
        if (xSign and !nIsOdd) {
            return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .ROOTN_BAD_ARGS); // even root of negative
        }
        return rootnFNZ(x, n, rounding, ctxnull);
    }
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    if (xSign and nIsOdd) {
        return if (n < 0) d.d128_zero(true, 0) else d.D128_NEG_INFINITY;
    }
    if (xSign) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .ROOTN_BAD_ARGS); // −inf, even n
    }
    return if (n < 0) d.d128_zero(false, 0) else d.D128_POS_INFINITY; // +inf
}

pub fn d128_rootn_tte(x: D128, n: i64) D128 {
    return d128_rootn_rnd_ctxnull(x, n, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_rootn_rnd(x: D128, n: i64, rnd: Round) D128 {
    return d128_rootn_rnd_ctxnull(x, n, rnd, null);
}
pub fn d128_rootn_ctx(x: D128, n: i64, ctx: *Context) D128 {
    return d128_rootn_rnd_ctxnull(x, n, ctx.round, ctx);
}

// MARK: - Tests

const print = @import("d128_print.zig");
const expect = std.testing.expect;

fn approx(x: D128, comptime lit: []const u8) bool {
    var buf: [64]u8 = undefined;
    const nn = print.d128_format(x, print.FORMAT_AUTO, &buf);
    return std.mem.startsWith(u8, buf[0..@intCast(nn)], lit);
}

test "rootn power-of-two and general" {
    // rootn(16, 4) = 2 (two sqrts).
    try expect(approx(d128_rootn_tte(d.decimalFNZ_64x64(false, 0, 16, 0), 4), "2"));
    // rootn(27, 3) = 3 (general, via pow).
    try expect(approx(d128_rootn_tte(d.decimalFNZ_64x64(false, 0, 27, 0), 3), "3"));
    // rootn(-8, 3) = -2 (odd root of negative).
    const r = d128_rootn_tte(d.decimalFNZ_64x64(true, 0, 8, 0), 3);
    try expect(d.d128_isNegative(r) and approx(nc.d128_abs(r), "2"));
}

test "rootn special cases" {
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    // rootn(x, 0) → NaN + invalid.
    try expect(d.d128_isQNAN(d128_rootn_ctx(d.decimalFNZ_64x64(false, 0, 5, 0), 0, &ctx)) and ctx.isSet(.INVALID_OPERATION));
    // even root of negative → NaN.
    try expect(d.d128_isQNAN(d128_rootn_tte(d.decimalFNZ_64x64(true, 0, 4, 0), 2)));
    // rootn(0, 2) = 0; rootn(0, -1) = +inf.
    try expect(d.d128_isZER(d128_rootn_tte(d.d128_zero(false, 0), 2)));
    try expect(d.d128_isINF(d128_rootn_tte(d.d128_zero(false, 0), -1)));
}
