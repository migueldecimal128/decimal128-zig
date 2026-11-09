//! ln / log10 over the 48-digit D48 domain (D48ZigWorkOrder.md Phase 3; Swift
//! D128LogD48.swift). Line-for-line the D38 kernel in d128_log.zig: argument
//! reduction x = k·10^e, square-root reduction until |c' − 1| < 0.02, then the
//! [11/12] Padé kernel (d48_log_constants.zig).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const finalize = @import("finalize.zig");
const U256 = @import("../primitive/u256.zig").U256;
const u320m = @import("../primitive/u320.zig");
const U192 = u320m.U192;
const U320 = u320m.U320;
const recip = @import("../primitive/div_pow10_recipmul320.zig");
const decide = @import("d48_decide.zig");
const d48addsub = @import("d48_addsub.zig");
const d48_cmpMag = @import("d48_compare.zig").d48_cmpMag;
const d48div = @import("d48_div.zig");
const d48fma = @import("d48_fma.zig");
const d48sqrt = @import("d48_sqrt.zig");
const lc = @import("d48_log_constants.zig");

/// P(z)/Q(z) by Horner's method with fused multiply-adds. Shared by the
/// ln/log10 and exp/exp10 kernels.
pub fn d48_padeEval(zArg: D48, P: []const D48, Q: []const D48) D48 {
    var pAcc = P[P.len - 1];
    var i: i64 = @as(i64, @intCast(P.len)) - 2;
    while (i >= 0) : (i -= 1) {
        pAcc = d48fma.d48_fma(pAcc, zArg, P[@intCast(i)]);
    }
    var qAcc = Q[Q.len - 1];
    i = @as(i64, @intCast(Q.len)) - 2;
    while (i >= 0) : (i -= 1) {
        qAcc = d48fma.d48_fma(qAcc, zArg, Q[@intCast(i)]);
    }
    return d48div.d48_divide(pAcc, qAcc);
}

/// The leading decimal digit of x rounded to nearest (ties away), in [1,10];
/// callers treat 10 as 1 with the exponent bumped.
fn extractKMostSigDigitRounded(x: D48) i64 {
    const digitLen = d48mod.d48_digitLen(x);
    if (digitLen == 1) {
        return x.coeffDw0;
    }
    const qr = recip.divPow10_checked_q320res(d48mod.d48_u320(x), digitLen - 1);
    var dd: i64 = qr.quotDw0;
    if ((qr.residue == residue.RESIDUE_HALF) or (qr.residue == residue.RESIDUE_GT_HALF)) {
        dd += 1; // ties away from zero
    }
    return dd;
}

/// The 48-digit ln / log10 of a positive finite-nonzero value, before lowering
/// to D128; pow consumes it directly so y · log10(x) keeps full precision.
/// `xd` is the sign-stripped operand.
pub fn d48_logMagnitude(xd: D48, isLog10: bool) D48 {
    // Argument reduction: x = k·10^e with k the rounded leading digit, so
    // c' = x / (k·10^e) ∈ [~0.75, 1.5).
    var eExp = d48mod.d48_sciExp(xd);
    var k = extractKMostSigDigitRounded(xd);
    if (k == 10) {
        k = 1;
        eExp += 1;
    }

    const divisor = d48mod.d48_fromSignQExp_160(false, eExp, U192{ .v = @intCast(k) });
    var cPrime = d48div.d48_divide(xd, divisor);

    // Square-root reduction until |c' − 1| < 0.02; ln(c') = 2^N · ln(c'^(1/2^N)).
    var zArg = d48addsub.d48_subtract(cPrime, lc.D48_ONE);
    var sqrtCount: i64 = 0;
    while (d48_cmpMag(zArg, lc.D48_Z_THRESHOLD) >= 0) {
        cPrime = d48sqrt.d48_sqrt(cPrime);
        zArg = d48addsub.d48_subtract(cPrime, lc.D48_ONE);
        sqrtCount += 1;
    }

    const pWeights: []const D48 = if (isLog10) &lc.padeLog10PWeights else &lc.padeLnPWeights;
    var r = d48_padeEval(zArg, pWeights, &lc.padeLogQWeights);
    r = d48mod.d48_multiply(r, zArg); // log(c'^(1/2^N)) ~ z·P(z)/Q(z)
    const twoPowN = d48mod.d48_fromInt32(@as(i64, 1) << @intCast(sqrtCount));
    const eVal = d48mod.d48_fromInt32(eExp);

    if (isLog10) {
        // log10(x) = 2^N·r + log10(k) + e
        r = d48fma.d48_fma(r, twoPowN, lc.D48_LOG10_TABLE[@intCast(k)]);
        r = d48addsub.d48_add(r, eVal);
    } else {
        // ln(x) = 2^N·r + ln(k) + e·ln(10)
        r = d48fma.d48_fma(r, twoPowN, lc.D48_LN_TABLE[@intCast(k)]);
        r = d48fma.d48_fma(eVal, lc.D48_LN10, r);
    }
    return r;
}

/// D128 → D48, exact (a 34-digit coefficient fits).
pub inline fn d48_fromD128(x: D128, sign: bool) D48 {
    return d48mod.d48_fromSignQExp_160(sign, d.d128_qExp(x), U192{ .v = d.d128_u128(x).v });
}

/// Error bound of the D48 ln / log10 kernel in units of the last digit (relative:
/// argument reduction keeps |c' − 1| < 0.02, so no cancellation): the measured
/// maximum on transc_truth.txt is 93 (d48_bounds_test.zig). ln / log10 have no
/// exact rule beyond ln(1) and log10(10^k), so they don't run the boundary test:
/// a result near a rounding boundary is rounded as is (the documented gap).
pub const E_LOG_D48 = U320.fromDw0(10_000);

fn isPowerOfTen(x: D128) bool {
    var c = d.d128_u128(x).v;
    while (c % 10 == 0) c /= 10;
    return c == 1;
}

pub fn logImplFNZ_d48(x: D128, isLog10: bool, rounding: Round, ctxnull: ?*Context) D128 {
    const r = d48_logMagnitude(d48_fromD128(x, false), isLog10);
    // Exact: ln(1) = 0 and log10(10^k) = k. Everything else is inexact.
    if (d48mod.d48_isZero(r) or (isLog10 and isPowerOfTen(x))) {
        return decide.finalizeD48_ctxnull(r, rounding, ctxnull);
    }
    const result = decide.finalizeD48_ctxnull(r, rounding, ctxnull);
    if (ctxnull) |c| return ctx_mod.ctxSignalInexact_ctxnull(c, result);
    return result;
}
