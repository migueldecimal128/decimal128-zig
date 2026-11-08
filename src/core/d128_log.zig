//! ln / log10 (correctly rounded). Argument reduction x = k·10^e into [~0.75,
//! 1.5), variable square-root reduction until z = c'−1 is Padé-small, then a
//! rational Padé kernel in the 38-digit D38 domain. `d38_padeEval` and
//! `d38_logMagnitude` are shared with exp / pow.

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
const div_pow10 = @import("div_pow10.zig");
const d38addsub = @import("d38_addsub.zig");
const d38_cmpMag = @import("d38_compare.zig").d38_cmpMag;
const d38div = @import("d38_div.zig");
const d38fma = @import("d38_fma.zig");
const d38sqrt = @import("d38_sqrt.zig");
const tables = @import("../primitive/primitive_tables.zig");
const lc = @import("d128_log_constants.zig");
const verify = @import("../verify.zig").verify;
const wide_d48 = @import("build_options").wide_d48;
const logd48 = @import("d128_log_d48.zig");

pub fn d38_padeEval(zArg: D38, P: []const D38, Q: []const D38) D38 {
    var pAcc = P[P.len - 1];
    var i: i64 = @as(i64, @intCast(P.len)) - 2;
    while (i >= 0) : (i -= 1) {
        pAcc = d38fma.d38_fma(pAcc, zArg, P[@intCast(i)]);
    }
    var qAcc = Q[Q.len - 1];
    i = @as(i64, @intCast(Q.len)) - 2;
    while (i >= 0) : (i -= 1) {
        qAcc = d38fma.d38_fma(qAcc, zArg, Q[@intCast(i)]);
    }
    return d38div.d38_divide(pAcc, qAcc);
}

// The leading decimal digit of x rounded to nearest (ties away), in [1,10].
fn extractKMostSigDigitRounded(x: D38) i64 {
    const digitLen = d38mod.d38_digitLen(x);
    if (digitLen == 1) {
        return x.coeffLo64;
    }
    const qr = div_pow10.div_128_pow10_checked_q128res(d38mod.d38_u128(x), digitLen - 1);
    var dd = qr.quotDw0;
    if ((qr.residue == residue.RESIDUE_HALF) or (qr.residue == residue.RESIDUE_GT_HALF)) {
        dd += 1; // ties away from zero
    }
    return dd;
}

// True iff x is exactly an integer power of ten (1·10^n) — the log10 fast path.
fn isExactPowerOf10(x: D128) bool {
    const digitLen = d.d128_digitLen(x);
    const c = d.d128_u128(x);
    return tables.cmp_int_128x128_pow10(c.dw0(), c.dw1(), digitLen - 1) == 0;
}

pub fn d38_logMagnitude(xd: D38, isLog10: bool) D38 {
    var eExp = d38mod.d38_sciExp(xd);
    var k = extractKMostSigDigitRounded(xd);
    if (k == 10) {
        k = 1;
        eExp += 1;
    }

    const divisor = d38mod.d38_fromSignQExp_64x64(false, eExp, k, 0);
    var cPrime = d38div.d38_divide(xd, divisor);

    var zArg = d38addsub.d38_subtract(cPrime, lc.D38_ONE);
    var sqrtCount: i64 = 0;
    while (d38_cmpMag(zArg, lc.D38_Z_THRESHOLD) >= 0) {
        cPrime = d38sqrt.d38_sqrt(cPrime);
        zArg = d38addsub.d38_subtract(cPrime, lc.D38_ONE);
        sqrtCount += 1;
    }

    const pWeights: []const D38 = if (isLog10) &lc.padeLog10PWeights else &lc.padeLnPWeights;
    var r = d38_padeEval(zArg, pWeights, &lc.padeLogQWeights);
    r = d38mod.d38_multiply(r, zArg); // log(c'^(1/2^N)) ~ z·P(z)/Q(z)
    const twoPowN = d38mod.d38_fromInt32(@as(i64, 1) << @intCast(sqrtCount));
    const eVal = d38mod.d38_fromInt32(eExp);

    if (isLog10) {
        r = d38fma.d38_fma(r, twoPowN, lc.D38_LOG10_TABLE[@intCast(k)]);
        r = d38addsub.d38_add(r, eVal);
    } else {
        r = d38fma.d38_fma(r, twoPowN, lc.D38_LN_TABLE[@intCast(k)]);
        r = d38fma.d38_fma(eVal, lc.D38_LN10, r);
    }
    return r;
}

fn logImplFNZ(x: D128, isLog10: bool, rounding: Round, ctxnull: ?*Context) D128 {
    const xd = d38mod.d38_fromSignQExp_64x64(false, d.d128_qExp(x), x.ubdLo64, d.d128_hi49(x));
    const r = d38_logMagnitude(xd, isLog10);

    const result = finalize.finalize_128_ctxnull(d38mod.d38_signFlag(r), d38mod.d38_qExp(r), d38mod.d38_u128(r), residue.RESIDUE_EXACT, rounding, ctxnull);

    if (d38mod.d38_isZero(r)) {
        return result;
    }
    if (ctxnull) |c| return ctx_mod.ctxSignalInexact_ctxnull(c, result);
    return result;
}

fn logDispatch(x: D128, isLog10: bool, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, true); // log(±0) = −inf
        }
        if (d.d128_signFlag(x)) {
            return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .LOG_OF_NEG_NUMBER);
        }
        if (isLog10 and isExactPowerOf10(x)) {
            return D128.from_value(d.d128_sciExp(x)); // log10(10^n) = n exactly
        }
        if (comptime wide_d48) return logd48.logImplFNZ_d48(x, isLog10, rounding, ctxnull);
        return logImplFNZ(x, isLog10, rounding, ctxnull);
    }
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .LOG_OF_NEG_NUMBER);
    }
    return d.D128_POS_INFINITY; // log(+inf) = +inf
}

pub fn d128_ln_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return logDispatch(x, false, rounding, ctxnull);
}
pub fn d128_ln_tte(x: D128) D128 {
    return d128_ln_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_ln_rnd(x: D128, rnd: Round) D128 {
    return d128_ln_rnd_ctxnull(x, rnd, null);
}
pub fn d128_ln_ctx(x: D128, ctx: *Context) D128 {
    return d128_ln_rnd_ctxnull(x, ctx.round, ctx);
}

pub fn d128_log10_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return logDispatch(x, true, rounding, ctxnull);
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
