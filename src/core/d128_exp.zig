//! exp / exp10 (correctly rounded). Range reduction (n = round(x/ln10) for exp,
//! round(x) for exp10), then exp(r) = exp(r/8)^8 via a rational Padé kernel and
//! three squarings in the 38-digit D38 domain. `d128_exp10_from_d38` is shared with pow.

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
const d38addsub = @import("d38_addsub.zig");
const d38div = @import("d38_div.zig");
const d38fma = @import("d38_fma.zig");
const d38round = @import("d38_round_to_integral.zig");
const mul_256_256x256 = @import("../primitive/u256_mul.zig").mul_256_256x256;
const U256 = @import("../primitive/u256.zig").U256;
const U128 = @import("../primitive/u128.zig").U128;
const ec = @import("d128_exp_constants.zig");
const lc = @import("d128_log_constants.zig");
const d38_padeEval = @import("d128_log.zig").d38_padeEval;
const verify = @import("../verify.zig").verify;
const wide_d48 = @import("build_options").wide_d48;
const expd48 = @import("d128_exp_d48.zig");

const INT64_MIN: i64 = std.math.minInt(i64);

fn forceInexact(dd: D128, ctxnull: ?*Context) D128 {
    if (ctxnull) |c| return ctx_mod.ctxSignalInexact_ctxnull(c, dd);
    return dd;
}

fn transcendentalOverflow(rounding: Round, ctxnull: ?*Context) D128 {
    return finalize.finalizeOverflow_ctxnull(false, rounding, ctxnull);
}
fn transcendentalUnderflow(rounding: Round, ctxnull: ?*Context) D128 {
    return finalize.finalizeUnderflowFullySwamped(false, rounding, ctxnull);
}

fn expImplFNZ(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_sciExp(x) >= 6) {
        return if (d.d128_signFlag(x)) transcendentalUnderflow(rounding, ctxnull) else transcendentalOverflow(rounding, ctxnull);
    }
    const xd = d38mod.d38_fromSignQExp_64x64(d.d128_signFlag(x), d.d128_qExp(x), x.ubdLo64, d.d128_hi49(x));

    // Range reduction: n = round(x/ln10), r = x − n·ln10.
    const nDec = d38round.d38_roundToIntegralTiesToAway(d38div.d38_divide(xd, lc.D38_LN10));
    const n = d38round.d38_toLongOrMin(nDec);
    var r = xd;
    if (n != 0) {
        const nMag: i64 = if (n < 0) -n else n;
        const nLn10 = mul_256_256x256(ec.U256_LN10_50_COEFF.dw0(), ec.U256_LN10_50_COEFF.dw1(), ec.U256_LN10_50_COEFF.dw2(), ec.U256_LN10_50_COEFF.dw3(), nMag, 0, 0, 0);
        const xdCoeff = U256.new(xd.coeffLo64, xd.coeffHi64, 0, 0);
        r = d38fma.d38_addWide(d38mod.d38_signFlag(xd), d38mod.d38_qExp(xd), xdCoeff, n > 0, ec.LN10_50_QEXP, nLn10);
    }

    // exp(r) = exp(r/8)^8 — three squarings.
    const rPrime = d38div.d38_divide(r, ec.D38_EIGHT);
    var e = d38_padeEval(rPrime, &ec.padeExpPWeights, &ec.padeExpQWeights);
    e = d38mod.d38_square(e);
    e = d38mod.d38_square(e);
    e = d38mod.d38_square(e);

    const result = finalize.finalize_128_ctxnull(false, d38mod.d38_qExp(e) + n, d38mod.d38_u128(e), residue.RESIDUE_EXACT, rounding, ctxnull);
    return forceInexact(result, ctxnull);
}

pub fn d128_exp10_from_d38(xd: D38, rounding: Round, ctxnull: ?*Context) D128 {
    // Exact fast path: 10^(integer) is exact.
    const l = d38round.d38_toLongOrMin(xd);
    if (l != INT64_MIN) {
        if (l > 6144) return transcendentalOverflow(rounding, ctxnull);
        if (l < -6176) return transcendentalUnderflow(rounding, ctxnull);
        return finalize.finalize_128_ctxnull(false, l, U128{ .v = 1 }, residue.RESIDUE_EXACT, rounding, ctxnull);
    }

    // Range reduction: n = round(x), r = x − n in [−0.5, 0.5] (exact, no ln10).
    const nDec = d38round.d38_roundToIntegralTiesToAway(xd);
    const nLong = d38round.d38_toLongOrMin(nDec);
    if (nLong == INT64_MIN) {
        return if (d38mod.d38_signFlag(xd)) transcendentalUnderflow(rounding, ctxnull) else transcendentalOverflow(rounding, ctxnull);
    }
    if (nLong > 6200) return transcendentalOverflow(rounding, ctxnull);
    if (nLong < -6200) return transcendentalUnderflow(rounding, ctxnull);
    const n = nLong;
    const r = d38addsub.d38_subtract(xd, nDec);

    const rPrime = d38div.d38_divide(r, ec.D38_EIGHT);
    var z = d38_padeEval(rPrime, &ec.padeExp10PWeights, &ec.padeExp10QWeights);
    z = d38mod.d38_square(z);
    z = d38mod.d38_square(z);
    z = d38mod.d38_square(z);

    const result = finalize.finalize_128_ctxnull(false, d38mod.d38_qExp(z) + n, d38mod.d38_u128(z), residue.RESIDUE_EXACT, rounding, ctxnull);
    return forceInexact(result, ctxnull);
}

fn exp10ImplFNZ(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const xd = d38mod.d38_fromSignQExp_64x64(d.d128_signFlag(x), d.d128_qExp(x), x.ubdLo64, d.d128_hi49(x));
    return d128_exp10_from_d38(xd, rounding, ctxnull);
}

fn expDispatch(x: D128, isExp10: bool, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            return d.d128_fromInt64(1); // exp(±0) = 1
        }
        if (comptime wide_d48) {
            return if (isExp10) expd48.exp10ImplFNZ_d48(x, rounding, ctxnull) else expd48.expImplFNZ_d48(x, rounding, ctxnull);
        }
        return if (isExp10) exp10ImplFNZ(x, rounding, ctxnull) else expImplFNZ(x, rounding, ctxnull);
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
