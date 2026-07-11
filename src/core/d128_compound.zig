//! compound(x, n) = (1 + x)^n — the finance compounding operation, delegating to
//! pown(1 + x, n) with the x < −1 / x = −1 edge cases handled.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const addsub = @import("d128_arith_addsub.zig");
const pown = @import("d128_pown.zig");
const verify = @import("../verify.zig").verify;

fn compoundFNZ(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    const t = addsub.d128_add_rnd_ctxnull(d.d128_fromInt64(1), x, rounding, ctxnull);
    if (d.d128_signFlag(t) and !d.d128_isZER(t)) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .COMPOUND_X_LT_NEG_ONE); // x < −1
    }
    if (n == 0) {
        return d.d128_fromInt64(1);
    }
    if (d.d128_isZER(t)) {
        // x = −1 exactly.
        if (n < 0) {
            return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, false); // +inf
        }
        const nCapped: i64 = if (n < 10000) n else 10000;
        const qx = d.d128_qExp(x);
        return d.d128_zero(false, nCapped * (if (qx < 0) qx else 0));
    }
    const result = pown.d128_pown_rnd_ctxnull(t, n, rounding, ctxnull);
    if (d.d128_isZER(result)) {
        const absN: i64 = if (n < 0) -n else n;
        const qx = d.d128_qExp(x);
        var qp: i64 = absN * (if (qx < 0) qx else 0);
        if (qp > 6111) qp = 6111;
        if (qp < -6176) qp = -6176;
        return d.d128_zero(false, qp);
    }
    return result;
}

pub fn d128_compound_rnd_ctxnull(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            return d.d128_fromInt64(1); // (1 ± 0)^n = 1
        }
        return compoundFNZ(x, n, rounding, ctxnull);
    }
    if (d.d128_isNAN(x)) {
        if (n == 0 and d.d128_isQNAN(x)) {
            return d.d128_fromInt64(1);
        }
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .COMPOUND_X_LT_NEG_ONE); // −inf < −1
    }
    if (n > 0) return d.D128_POS_INFINITY;
    if (n == 0) return d.d128_fromInt64(1);
    return d.d128_zero(false, 0); // n < 0 → +0
}

pub fn d128_compound_tte(x: D128, n: i64) D128 {
    return d128_compound_rnd_ctxnull(x, n, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_compound_rnd(x: D128, n: i64, rnd: Round) D128 {
    return d128_compound_rnd_ctxnull(x, n, rnd, null);
}
pub fn d128_compound_ctx(x: D128, n: i64, ctx: *Context) D128 {
    return d128_compound_rnd_ctxnull(x, n, ctx.round, ctx);
}

// MARK: - Tests

const print = @import("d128_print.zig");
const expect = std.testing.expect;

fn approx(x: D128, comptime lit: []const u8) bool {
    var buf: [64]u8 = undefined;
    const nn = print.d128_format(x, print.FORMAT_AUTO, &buf);
    return std.mem.startsWith(u8, buf[0..@intCast(nn)], lit);
}

test "compound = (1+x)^n" {
    // compound(0.05, 3) = 1.05^3 = 1.157625.
    try expect(approx(d128_compound_tte(d.decimalFNZ_64x64(false, -2, 5, 0), 3), "1.157625"));
    // compound(x, 0) = 1; compound(0, n) = 1.
    try expect(d.d128_u128(d128_compound_tte(d.decimalFNZ_64x64(false, -2, 5, 0), 0)).v == 1);
    try expect(d.d128_u128(d128_compound_tte(d.d128_zero(false, 0), 5)).v == 1);
}

test "compound edge cases" {
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    // x < -1 → NaN + invalid.
    try expect(d.d128_isQNAN(d128_compound_ctx(d.decimalFNZ_64x64(true, 0, 2, 0), 3, &ctx)) and ctx.isSet(.INVALID_OPERATION));
    // x = -1 exactly, n > 0 → +0.
    try expect(d.d128_isZER(d128_compound_tte(d.decimalFNZ_64x64(true, 0, 1, 0), 3)));
    // x = -1, n < 0 → +inf.
    try expect(d.d128_isINF(d128_compound_ctx(d.decimalFNZ_64x64(true, 0, 1, 0), -2, &ctx)) and ctx.isSet(.DIVISION_BY_ZERO));
}
