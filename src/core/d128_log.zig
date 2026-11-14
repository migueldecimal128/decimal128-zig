//! Natural log and base-10 log. The finite non-zero magnitude is computed in the
//! 48-digit D48 domain (d128_log_d48.zig: argument reduction, square-root
//! reduction, an [11/12] Padé approximation), then rounded once into D128 with
//! the caller's rounding. Correctly rounded except in the documented 1-ulp gap
//! for arguments very close to 1 in directed modes (CrossPlatformArchitecture.md
//! §12).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const tables = @import("../primitive/primitive_tables.zig");
const verify = @import("../verify.zig").verify;
const d48mod = @import("d48.zig");
const logd48 = @import("d128_log_d48.zig");
const decide = @import("d48_decide.zig");
pub fn d128_ln_tte(x: D128) D128 {
    return d128_ln_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_ln_rnd(x: D128, rnd: Round) D128 {
    return d128_ln_rnd_ctxnull(x, rnd, null);
}
pub fn d128_ln_ctx(x: D128, ctx: *Context) D128 {
    return d128_ln_rnd_ctxnull(x, ctx.round, ctx);
}

pub fn d128_ln_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return logDispatch(x, false, rounding, ctxnull);
}
pub fn d128_log10_tte(x: D128) D128 {
    return d128_log10_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_log10_rnd(x: D128, rnd: Round) D128 {
    return d128_log10_rnd_ctxnull(x, rnd, null);
}
pub fn d128_log10_ctx(x: D128, ctx: *Context) D128 {
    return d128_log10_rnd_ctxnull(x, ctx.round, ctx);
}

pub fn d128_log10_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return logDispatch(x, true, rounding, ctxnull);
}

fn logDispatch(x: D128, isLog10: bool, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, true); // log(±0) = −inf
        }
        if (d.d128_signFlag(x)) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .LOG_OF_NEG_NUMBER, d.D128_QNAN0);
        }
        if (isLog10 and isExactPowerOf10(x)) {
            return D128.from_value(d.d128_sciExp(x)); // log10(10^n) = n exactly
        }
        return logImplFNZ(x, isLog10, rounding, ctxnull);
    }
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .LOG_OF_NEG_NUMBER, d.D128_QNAN0);
    }
    return d.D128_POS_INFINITY; // log(+inf) = +inf
}

fn logImplFNZ(x: D128, isLog10: bool, rounding: Round, ctxnull: ?*Context) D128 {
    const r = logd48.d48_logMagnitude(logd48.d48_fromD128(x, false), isLog10);
    const result = decide.finalizeD48_ctxnull(r, rounding, ctxnull);

    // A non-zero ln/log10 of a finite value is irrational -- always INEXACT. The
    // final round usually sets it, but when the 48-digit value lands on an
    // exact-looking value the round sees no residue, so force the flag. (r == 0
    // is the lone exact case, ln(1) = 0; log10 exacts are power-of-10
    // fast-pathed in logDispatch.) ln / log10 have no exact rule beyond those,
    // so they don't run the boundary test: a result near a rounding boundary is
    // rounded as is (the documented 1-ulp gap near 1, CrossPlatformArchitecture.md §12).
    if (d48mod.d48_isZero(r)) {
        return result;
    }
    return decide.d48_forceInexact(result, ctxnull);
}

// True iff x is exactly an integer power of ten (1·10^n) — the log10 fast path.
pub fn isExactPowerOf10(x: D128) bool {
    const digitLen = d.d128_digitLen(x);
    const c = d.d128_u128(x);
    return tables.cmp_int_128x128_pow10(c.dw0(), c.dw1(), digitLen - 1) == 0;
}

// MARK: - Tests

const parse = @import("d128_parse.zig");
const print = @import("d128_print.zig");
const expect = std.testing.expect;

fn approx(x: D128, comptime lit: []const u8) bool {
    // Compare the first ~30 significant digits of the scientific rendering.
    var buf: [64]u8 = undefined;
    const n = print.d128_format(x, print.FORMAT_AUTO, &buf);
    const s = buf[0..@intCast(n)];
    return std.mem.startsWith(u8, s, lit);
}

test "log10 exact powers of ten" {
    try expect(d.d128_u128(d128_log10_tte(d.decimalFNZ_64x64(false, 0, 1000, 0))).v == 3); // log10(1000)=3
    try expect(d.d128_isZER(d128_log10_tte(d.decimalFNZ_64x64(false, 0, 1, 0)))); // log10(1)=0
    // log10(100000) = 5.
    try expect(d.d128_u128(d128_log10_tte(d.decimalFNZ_64x64(false, 5, 1, 0))).v == 5);
}

test "ln and log10 of known values" {
    // ln(1) = 0 exactly.
    try expect(d.d128_isZER(d128_ln_tte(d.decimalFNZ_64x64(false, 0, 1, 0))));
    // ln(10) ≈ 2.302585092994045684017991454684364...
    try expect(approx(d128_ln_tte(d.decimalFNZ_64x64(false, 0, 10, 0)), "2.302585092994045684017991454684"));
    // log10(2) ≈ 0.301029995663981195213738894724...
    try expect(approx(d128_log10_tte(d.decimalFNZ_64x64(false, 0, 2, 0)), "0.301029995663981195213738894724"));
    // ln of negative → NaN + invalid.
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    try expect(d.d128_isQNAN(d128_ln_ctx(d.decimalFNZ_64x64(true, 0, 1, 0), &ctx)) and ctx.isSet(.INVALID_OPERATION));
    // ln(0) = -inf + divByZero.
    try expect(d.d128_isINF(d128_ln_ctx(d.d128_zero(false, 0), &ctx)) and ctx.isSet(.DIVISION_BY_ZERO));
}
