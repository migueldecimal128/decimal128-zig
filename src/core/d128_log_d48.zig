//! ln / log10 over the 48-digit D48 domain (D48ZigPrototypeWorkOrder.md Phase 3).
//! Line-for-line the D38 kernel in d128_log.zig: argument reduction x = k·10^e,
//! square-root reduction until |c'−1| < 0.02, then the [11/12] Padé kernel
//! (d48_log_constants.zig). Selected by `-Dwide=d48`.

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
const n320 = @import("../primitive/u320_native.zig");
const d48addsub = @import("d48_addsub.zig");
const d48_cmpMag = @import("d48_compare.zig").d48_cmpMag;
const d48div = @import("d48_div.zig");
const d48fma = @import("d48_fma.zig");
const d48sqrt = @import("d48_sqrt.zig");
const lc = @import("d48_log_constants.zig");
const w96 = @import("w96.zig");
const wt = @import("w96_transcendental.zig");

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

// The leading decimal digit of x rounded to nearest (ties away), in [1,10].
fn extractKMostSigDigitRounded(x: D48) i64 {
    const digitLen = d48mod.d48_digitLen(x);
    if (digitLen == 1) {
        return x.coeffDw0;
    }
    const qr = n320.divPow10_checked_q320res(d48mod.d48_u320(x), digitLen - 1);
    var dd: i64 = @intCast(qr.quot);
    if ((qr.residue == residue.RESIDUE_HALF) or (qr.residue == residue.RESIDUE_GT_HALF)) {
        dd += 1; // ties away from zero
    }
    return dd;
}

pub fn d48_logMagnitude(xd: D48, isLog10: bool) D48 {
    var eExp = d48mod.d48_sciExp(xd);
    var k = extractKMostSigDigitRounded(xd);
    if (k == 10) {
        k = 1;
        eExp += 1;
    }

    const divisor = d48mod.d48_fromSignQExp_160(false, eExp, @intCast(k));
    var cPrime = d48div.d48_divide(xd, divisor);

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
        r = d48fma.d48_fma(r, twoPowN, lc.D48_LOG10_TABLE[@intCast(k)]);
        r = d48addsub.d48_add(r, eVal);
    } else {
        r = d48fma.d48_fma(r, twoPowN, lc.D48_LN_TABLE[@intCast(k)]);
        r = d48fma.d48_fma(eVal, lc.D48_LN10, r);
    }
    return r;
}

/// D128 → D48, exact (a 34-digit coefficient fits).
pub inline fn d48_fromD128(x: D128, sign: bool) D48 {
    return d48mod.d48_fromSignQExp_160(sign, d.d128_qExp(x), d.d128_u128(x).v);
}

/// Round a D48 result once into decimal128.
pub inline fn finalizeD48_ctxnull(r: D48, rounding: Round, ctxnull: ?*Context) D128 {
    return finalize.finalize_256_ctxnull(d48mod.d48_signFlag(r), d48mod.d48_qExp(r), U256{ .v = d48mod.d48_u160(r) }, residue.RESIDUE_EXACT, rounding, ctxnull);
}

/// Error bound of the D48 ln / log10 kernel in units of the last digit (relative:
/// argument reduction keeps |c' − 1| < 0.02, so no cancellation). Phase 2's
/// simulation peaks near 10 units; the transc_vectors test measures the kernel.
pub const E_LOG_D48: u320 = 10_000;

fn isPowerOfTen(x: D128) bool {
    var c = d.d128_u128(x).v;
    while (c % 10 == 0) c /= 10;
    return c == 1;
}

pub fn logImplFNZ_d48(x: D128, isLog10: bool, rounding: Round, ctxnull: ?*Context) D128 {
    const r = d48_logMagnitude(d48_fromD128(x, false), isLog10);
    // Exact: ln(1) = 0 and log10(10^k) = k. Everything else is inexact.
    if (d48mod.d48_isZero(r) or (isLog10 and isPowerOfTen(x))) {
        return finalizeD48_ctxnull(r, rounding, ctxnull);
    }
    var result: D128 = undefined;
    if (!w96.ambiguous(d48mod.d48_u320(r), d48mod.d48_qExp(r), E_LOG_D48)) {
        result = finalizeD48_ctxnull(r, rounding, ctxnull);
    } else {
        const lnx = if (isLog10) d48_logMagnitude(d48_fromD128(x, false), false) else r;
        const w = if (isLog10) wt.log10W96(x, lnx) else wt.lnW96(x, lnx);
        result = w96.toD128Inexact(w, rounding, ctxnull);
    }
    if (ctxnull) |c| return ctx_mod.ctxSignalInexact_ctxnull(c, result);
    return result;
}
