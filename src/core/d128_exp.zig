//! exp(x) = e^x and exp10(x) = 10^x. The finite non-zero magnitude is computed
//! in the 48-digit D48 domain (d128_exp_d48.zig: range reduction, a [12/12] Padé
//! approximation, three squarings), then rounded once into D128 with the caller's
//! rounding. A non-special exp/exp10 result is irrational, hence always INEXACT.
//! Correctly rounded except in the documented 1-ulp gap for arguments very close
//! to 0 in directed modes (CrossPlatformArchitecture.md §12).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const verify = @import("../verify.zig").verify;
const expd48 = @import("d128_exp_d48.zig");

fn expDispatch(x: D128, isExp10: bool, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            return d.d128_fromInt64(1); // exp(±0) = 1 exactly
        }
        return if (isExp10) expd48.exp10ImplFNZ_d48(x, rounding, ctxnull) else expd48.expImplFNZ_d48(x, rounding, ctxnull);
    }
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    if (d.d128_signFlag(x)) {
        return d.d128_zero(false, 0); // exp(−inf) = +0
    }
    return d.D128_POS_INFINITY; // exp(+inf) = +inf
}

pub fn d128_exp_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return expDispatch(x, false, rounding, ctxnull);
}
pub fn d128_exp_tte(x: D128) D128 {
    return d128_exp_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_exp_rnd(x: D128, rnd: Round) D128 {
    return d128_exp_rnd_ctxnull(x, rnd, null);
}
pub fn d128_exp_ctx(x: D128, ctx: *Context) D128 {
    return d128_exp_rnd_ctxnull(x, ctx.round, ctx);
}

pub fn d128_exp10_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return expDispatch(x, true, rounding, ctxnull);
}
pub fn d128_exp10_tte(x: D128) D128 {
    return d128_exp10_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_exp10_rnd(x: D128, rnd: Round) D128 {
    return d128_exp10_rnd_ctxnull(x, rnd, null);
}
pub fn d128_exp10_ctx(x: D128, ctx: *Context) D128 {
    return d128_exp10_rnd_ctxnull(x, ctx.round, ctx);
}

// MARK: - Tests

const parse = @import("d128_parse.zig");
const print = @import("d128_print.zig");
const expect = std.testing.expect;

fn approx(x: D128, comptime lit: []const u8) bool {
    var buf: [64]u8 = undefined;
    const n = print.d128_format(x, print.FORMAT_AUTO, &buf);
    return std.mem.startsWith(u8, buf[0..@intCast(n)], lit);
}

test "exp of known values" {
    // exp(0) = 1.
    try expect(d.d128_u128(d128_exp_tte(d.d128_zero(false, 0))).v == 1);
    // exp(1) = e ≈ 2.718281828459045235360287471352662...
    try expect(approx(d128_exp_tte(d.decimalFNZ_64x64(false, 0, 1, 0)), "2.718281828459045235360287471352"));
    // exp(-inf) = +0, exp(+inf) = +inf.
    try expect(d.d128_isZER(d128_exp_tte(d.D128_NEG_INFINITY)));
    try expect(d.d128_isINF(d128_exp_tte(d.D128_POS_INFINITY)));
}

test "exp10 of known values" {
    // 10^0 = 1, 10^2 = 100 (exact integer fast path).
    try expect(d.d128_u128(d128_exp10_tte(d.d128_zero(false, 0))).v == 1);
    const hundred = d128_exp10_tte(d.decimalFNZ_64x64(false, 0, 2, 0));
    try expect(d.d128_sciExp(hundred) == 2);
    // 10^0.5 = sqrt(10) ≈ 3.162277660168379331998893544432719...
    try expect(approx(d128_exp10_tte(d.decimalFNZ_64x64(false, -1, 5, 0)), "3.162277660168379331998893544432"));
}
