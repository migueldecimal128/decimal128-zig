//! IEEE 754 decimal128 divide. PT (power-of-ten divisor) and CD-width-divisor
//! fast paths (integer-exact early-out, else a single scaled 128/64), else a
//! scaled-numerator 256/128 divide, all feeding finalize. (divideInteger /
//! remainder land in wave I — they need d128_roundToIntegral*.)

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const finalize = @import("finalize.zig");
const mul_pow10 = @import("../primitive/mul_pow10.zig");
const tables = @import("../primitive/primitive_tables.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const arith = @import("../primitive/u128_arith.zig");
const Quot128Rem64 = @import("../primitive/quot128_rem64.zig").Quot128Rem64;
const divRem_q128r64_128x64 = @import("../primitive/u128_divrem.zig").divRem_q128r64_128x64;
const u256DivResidue_128 = @import("../primitive/u256_div.zig").u256DivResidue_128;
const u256DivRem_128 = @import("../primitive/u256_div.zig").u256DivRem_128;
const mul_256_128x128 = @import("../primitive/u256_mul.zig").mul_256_128x128;
const U256 = @import("../primitive/u256.zig").U256;
const strip_s128sc_128 = @import("../primitive/u128_strip.zig").strip_s128sc_128;
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const U128 = @import("../primitive/u128.zig").U128;
const toint = @import("d128_to_integral.zig");
const verify = @import("../verify.zig").verify;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}

pub fn d128_divide_tte(x: D128, y: D128) D128 {
    return d128_divide_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_divide_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_divide_rnd_ctxnull(x, y, rnd, null);
}
pub fn d128_divide_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_divide_rnd_ctxnull(x, y, ctx.round, ctx);
}

// MARK: - divideInteger

/// divideInteger never rounds -- `trunc(x/y)` is exact (or NaN/Inf), so there
/// is no `_rnd`/`_tte` rung. `_ctxnull` is the general body; `_ctx` forwards
/// with a flag sink, and the bare form forwards with none. Mirrors remainder.
pub fn d128_divideInteger(x: D128, y: D128) D128 {
    return d128_divideInteger_ctxnull(x, y, null);
}
pub fn d128_divideInteger_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_divideInteger_ctxnull(x, y, ctx);
}

pub fn d128_divide_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const resultSign = d.d128_signFlag(x) != d.d128_signFlag(y);
    if (d.bothFinite(x, y)) {
        if (d.d128_isNotZER(x) and d.d128_isNotZER(y)) {
            return divFnzFnz_rnd_ctx(x, y, resultSign, rounding, ctxnull);
        }
        if (d.d128_isZER(x) and d.d128_isZER(y)) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_ZERO_BY_ZERO, d.D128_QNAN0);
        }
        if (d.d128_isZER(x)) {
            return d.d128_zero(resultSign, d.d128_qExp(x) - d.d128_qExp(y));
        }
        return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, resultSign);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    verify(d.d128_isINF(x) or d.d128_isINF(y), "");
    if (d.d128_isINF(x) and d.d128_isINF(y)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_INF_BY_INF, d.D128_QNAN0);
    }
    if (d.d128_isINF(y)) {
        return d.d128_zero(resultSign, -6176);
    }
    return d.d128_infinity(resultSign);
}

pub fn d128_remainderTrunc(x: D128, y: D128) D128 {
    return d128_remainderTrunc_ctxnull(x, y, null);
}

pub fn d128_remainderTrunc_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_remainderTrunc_ctxnull(x, y, ctx);
}

pub fn d128_remainderTrunc_ctxnull(x: D128, y: D128, ctxnull: ?*Context) D128 {
    if (d.bothFinite(x, y)) {
        if (d.d128_isNotZER(x) and d.d128_isNotZER(y)) {
            return remainderTruncFnzFnz(x, y);
        }
        if (d.d128_isZER(x) and d.d128_isNotZER(y)) {
            return d.d128_zero(d.d128_signFlag(x), imin(d.d128_qExp(x), d.d128_qExp(y)));
        }
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_BY_ZERO_IN_REMAINDER_OP, d.D128_QNAN0);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    if (d.d128_isINF(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .INF_NUMERATOR_IN_REMAINDER_OP, d.D128_QNAN0);
    }
    return x;
}

pub fn d128_remainderNear(x: D128, y: D128) D128 {
    return d128_remainderNear_ctxnull(x, y, null);
}

pub fn d128_remainderNear_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_remainderNear_ctxnull(x, y, ctx);
}

pub fn d128_remainderNear_ctxnull(x: D128, y: D128, ctxnull: ?*Context) D128 {
    if (d.bothFinite(x, y)) {
        if (d.d128_isNotZER(x) and d.d128_isNotZER(y)) {
            return remainderNearFnzFnz(x, y);
        }
        if (d.d128_isZER(x) and d.d128_isNotZER(y)) {
            return d.d128_zero(d.d128_signFlag(x), imin(d.d128_qExp(x), d.d128_qExp(y)));
        }
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_BY_ZERO_IN_REMAINDER_OP, d.D128_QNAN0);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    if (d.d128_isINF(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .INF_NUMERATOR_IN_REMAINDER_OP, d.D128_QNAN0);
    }
    return x;
}

pub fn d128_divideInteger_ctxnull(x: D128, y: D128, ctxnull: ?*Context) D128 {
    if (d.bothFinite(x, y)) {
        if (d.d128_isNotZER(x) and d.d128_isNotZER(y)) {
            return divIntFnzFnz_rnd_ctx(x, y, ctxnull);
        }
        const resultSign = d.d128_signFlag(x) != d.d128_signFlag(y);
        if (d.d128_isZER(x) and d.d128_isZER(y)) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_ZERO_BY_ZERO, d.D128_QNAN0);
        }
        if (d.d128_isZER(x)) {
            return d.d128_zero(resultSign, 0);
        }
        return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, resultSign);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    const resultSign = d.d128_signFlag(x) != d.d128_signFlag(y);
    verify(d.d128_isINF(x) or d.d128_isINF(y), "");
    if (d.d128_isINF(x) and d.d128_isINF(y)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_INF_BY_INF, d.D128_QNAN0);
    }
    if (d.d128_isINF(x)) {
        return d.d128_infinity(resultSign);
    }
    return d.d128_zero(resultSign, 0);
}

fn divFnzFnz_rnd_ctx(x: D128, y: D128, resultSign: bool, rounding: Round, ctxnull: ?*Context) D128 {
    const m = d.d128_digitLen(y) - 1;
    const yCoeff = d.d128_u128(y);
    const qPreferred = d.d128_qExp(x) - d.d128_qExp(y);
    if ((yCoeff.dw0() == tables.pow10_128_dw0(m)) and (yCoeff.dw1() == tables.pow10_128_dw1(m))) {
        return divPow10Divisor_rnd_ctx(x, resultSign, qPreferred, m, rounding, ctxnull);
    }

    // CD-width divisor (digitLen(y) <= 4, so m <= 3). Two sub-paths:
    //   (a) integer-exact: xCoeff / yCoeff has remainder 0, so qI already sits at the preferred
    //       exponent as the canonical cohort member -- return it directly, no scale and
    //       no trailing-zero strip. This is the ET band: one 128/64 divide.
    //   (b) inexact: the scaled dividend is exactly 34 + digitLen(y) <= 38 digits, so it
    //       fits 128 bits, and the divisor fits 64 bits -- the whole correctly-rounded
    //       result is a single 128/64 on the scaled numerator. This is the WD/XD
    //       scaled-numerator path (below) narrowed to 128-bit width; it stays 128 bits
    //       throughout rather than widening the dividend to 256 for a full-width divide.
    if (m <= 3) {
        const xCoeff = d.d128_u128(x);
        const qint = divRem_q128r64_128x64(xCoeff.dw0(), xCoeff.dw1(), yCoeff.dw0());
        if ((qint.remDw0 == 0) and !arith.isZero_bool_128(qint.quotDw0, qint.quotDw1)) {
            return finalize.finalize_128_ctxnull(resultSign, qPreferred, arith.fromLoHi_128_64x64(qint.quotDw0, qint.quotDw1), residue.RESIDUE_EXACT, rounding, ctxnull);
        }
        const digitLenDeltaCD = d.d128_digitLen(x) - (m + 1);
        const numeratorScaleCD = 34 - digitLenDeltaCD;
        verify(numeratorScaleCD > 0, "");
        const scaledNumCD = mulPow10_128_128(x.ubdLo64, d.d128_hi49(x), numeratorScaleCD);
        const qr = divRem_q128r64_128x64(scaledNumCD.dw0(), scaledNumCD.dw1(), yCoeff.dw0());
        const residueCD = residue.residueFromRemainderDivisor_64(qr.remDw0, yCoeff.dw0());
        var qZcd = qPreferred - numeratorScaleCD;
        var coefficientCD = arith.fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1);
        if ((residueCD == residue.RESIDUE_EXACT) and (qZcd < qPreferred)) {
            const ss = strip_s128sc_128(coefficientCD.dw0(), coefficientCD.dw1(), qPreferred - qZcd);
            coefficientCD = arith.fromLoHi_128_64x64(ss.strippedDw0, ss.strippedDw1);
            qZcd += ss.stripCount;
        }
        return finalize.finalize_128_ctxnull(resultSign, qZcd, coefficientCD, residueCD, rounding, ctxnull);
    }

    const digitLenDelta = d.d128_digitLen(x) - (m + 1);
    const numeratorScale = 34 - digitLenDelta;
    verify(numeratorScale > 0, "");

    const scaledNumerator = mul_pow10.mulPow10_256_128(x.ubdLo64, d.d128_hi49(x), numeratorScale);
    const qr = u256DivResidue_128(scaledNumerator, yCoeff);
    var qZ = qPreferred - numeratorScale;
    var coefficient = arith.fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1);

    if ((qr.residue == residue.RESIDUE_EXACT) and (qZ < qPreferred)) {
        const ss = strip_s128sc_128(coefficient.dw0(), coefficient.dw1(), qPreferred - qZ);
        coefficient = arith.fromLoHi_128_64x64(ss.strippedDw0, ss.strippedDw1);
        qZ += ss.stripCount;
    }

    return finalize.finalize_128_ctxnull(resultSign, qZ, coefficient, qr.residue, rounding, ctxnull);
}

// PT fast path: divide by a power of ten (value 10^(m + qExp(y))).
// The result is exact and keeps the dividend's coefficient: `Cx * 10^(qPreferred - m)`,
// where `qPreferred = qExp(x) - qExp(y)`. As in the general exact case, the natural
// exponent sits `m` below the preferred exponent, so strip up to `m` trailing zeros
// from `Cx` back toward it (no-op when `Cx` has none), then let `finalize` apply the
// usual range/clamp/subnormal handling. Never rounds.
fn divPow10Divisor_rnd_ctx(x: D128, resultSign: bool, qPreferred: i64, m: i64, rounding: Round, ctxnull: ?*Context) D128 {
    var qZ = qPreferred - m;
    var coefficient = d.d128_u128(x);
    if (m > 0) { // trailing zeros in Cx can move us back toward preferred
        const ss = strip_s128sc_128(coefficient.dw0(), coefficient.dw1(), m);
        coefficient = arith.fromLoHi_128_64x64(ss.strippedDw0, ss.strippedDw1);
        qZ += ss.stripCount;
    }
    return finalize.finalize_128_ctxnull(resultSign, qZ, coefficient, residue.RESIDUE_EXACT, rounding, ctxnull);
}

fn divIntFnzFnz_rnd_ctx(x: D128, y: D128, ctxnull: ?*Context) D128 {
    const q1 = d128_divide_rnd_ctxnull(x, y, Round.ROUND_TOWARD_ZERO, null); // quiet
    verify(d.d128_isFIN(q1), "");
    const q2 = toint.d128_roundToIntegralTowardZeroSignalInexact_ctxnull(q1, null);
    verify(d.d128_isFIN(q2), "");
    const q2Q = d.d128_qExp(q2);
    verify(q2Q >= 0, "");

    if (q2Q == 0) {
        return q2;
    }
    if (d.d128_isZER(q2)) {
        return d.d128_zero(d.d128_signFlag(q2), 0);
    }
    const zQ = q2Q;
    const digitLen = d.d128_digitLen(q2);
    const headroom = 34 - digitLen;
    if (headroom < zQ) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_INT_OVERFLOWS_COEFFICIENT, d.D128_QNAN0);
    }
    return d.decimalFNZ_128(d.d128_signFlag(q2), 0, mulPow10_128_128(q2.ubdLo64, d.d128_hi49(q2), zQ));
}

// MARK: - remainder

// RemainderExactWorkOrder.md §2. Both remainders are exact for every finite
// non-zero x and y, however large the quotient x/y (IEEE 754-2019 §5.3.1).
// Everything happens on coefficients at the common exponent
// e = min(qExp(x), qExp(y)):
//
//   X = |x|'s coefficient at e,  h = |y|'s coefficient at e,  r2 = X mod 2h
//
// r2 gives both the truncated remainder (r2 or r2 - h) and the parity of the
// truncated quotient (odd iff r2 >= h), which remainderNear needs for ties.
// When qExp(x) > qExp(y), X = xCoeff * 10^k is never formed: r2 = xCoeff * (10^k mod 2h)
// mod 2h. No quotient is ever formed, and the result's coefficient is below h
// (or below xCoeff when qExp(x) < qExp(y)), so it always fits 34 digits at e.
// Signs are applied last: the result takes the sign of x, or its negation
// when remainderNear rounds the quotient away from zero.

/// Whether qExp(x) < qExp(y) and the digit lengths alone show |y| > 2|x|:
/// both quotients are 0 and both remainders are x itself.
fn remQuotientIsZero(x: D128, y: D128) bool {
    const dd = d.d128_qExp(y) - d.d128_qExp(x);
    return (dd > 0) and (d.d128_digitLen(y) + dd > d.d128_digitLen(x) + 1);
}

/// h: |y|'s coefficient at e = min(qExp(x), qExp(y)). Below 10^35 once
/// remQuotientIsZero has been ruled out.
fn remDivisorAtMinExp(x: D128, y: D128) U128 {
    const dd = d.d128_qExp(y) - d.d128_qExp(x);
    if (dd <= 0) {
        return d.d128_u128(y);
    }
    verify(dd <= 34, "");
    return mulPow10_128_128(y.ubdLo64, d.d128_hi49(y), dd);
}

/// a mod m.
fn remMod(a: U128, m: U128) U128 {
    const qr = u256DivRem_128(U256.new(a.dw0(), a.dw1(), 0, 0), m);
    return arith.fromLoHi_128_64x64(qr.remDw0, qr.remDw1);
}

/// (a * b) mod m. The caller guarantees a * b / m < 2^128 (the u256DivRem_128
/// contract): here always a < 2^128 and b < m, or a, b < m.
fn remMulMod(a: U128, b: U128, m: U128) U128 {
    const p = mul_256_128x128(a.dw0(), a.dw1(), b.dw0(), b.dw1());
    const qr = u256DivRem_128(p, m);
    return arith.fromLoHi_128_64x64(qr.remDw0, qr.remDw1);
}

/// 10^k mod m, k in 1...12287, m >= 2. k <= 38 reads the table; larger k runs
/// left-to-right over 5-bit windows of k: acc <- acc^32 * 10^w mod m. Each
/// squaring has acc < m, and each window multiply has 10^w < 2^103, so every
/// quotient stays below 2^128.
fn remPow10Mod(k: i64, m: U128) U128 {
    if (k <= 38) {
        return remMod(tables.pow10U128(k), m);
    }
    var shift: i64 = 0;
    while ((k >> @intCast(shift)) > 31) {
        shift += 5;
    }
    var acc = remMod(tables.pow10U128(k >> @intCast(shift)), m);
    while (shift > 0) {
        shift -= 5;
        var i: i64 = 0;
        while (i < 5) {
            acc = remMulMod(acc, acc, m);
            i += 1;
        }
        const w = (k >> @intCast(shift)) & 31;
        if (w != 0) {
            acc = remMulMod(tables.pow10U128(w), acc, m);
        }
    }
    return acc;
}

/// r2 = X mod 2h, X = |x|'s coefficient at e = min(qExp(x), qExp(y)).
fn remCoeffMod2H(x: D128, y: D128, h: U128) U128 {
    const m = arith.shl_128_128(h.dw0(), h.dw1(), 1);
    const k = d.d128_qExp(x) - d.d128_qExp(y);
    if (k <= 0) {
        return remMod(d.d128_u128(x), m);
    }
    return remMulMod(d.d128_u128(x), remPow10Mod(k, m), m);
}

/// The finite result sign * r * 10^e; a zero r gives a zero of that sign.
fn remResult(sign: bool, e: i64, r: U128) D128 {
    if (arith.isZero_bool_128(r.dw0(), r.dw1())) {
        return d.d128_zero(sign, e);
    }
    return d.decimalFNZ_128(sign, e, r);
}

/// x - trunc(x/y) * y, exact.
fn remainderTruncFnzFnz(x: D128, y: D128) D128 {
    if (remQuotientIsZero(x, y)) {
        return x;
    }
    const h = remDivisorAtMinExp(x, y);
    const r2 = remCoeffMod2H(x, y, h);
    const e = imin(d.d128_qExp(x), d.d128_qExp(y));
    if (arith.cmp_int_128x128(r2.dw0(), r2.dw1(), h.dw0(), h.dw1()) >= 0) {
        return remResult(d.d128_signFlag(x), e, arith.sub_128_128x128(r2.dw0(), r2.dw1(), h.dw0(), h.dw1()));
    }
    return remResult(d.d128_signFlag(x), e, r2);
}

/// x - n * y, n = x/y rounded to the nearest integer, ties to even; exact.
fn remainderNearFnzFnz(x: D128, y: D128) D128 {
    if (remQuotientIsZero(x, y)) {
        return x;
    }
    const h = remDivisorAtMinExp(x, y);
    const r2 = remCoeffMod2H(x, y, h);
    const e = imin(d.d128_qExp(x), d.d128_qExp(y));
    const truncIsOdd = (arith.cmp_int_128x128(r2.dw0(), r2.dw1(), h.dw0(), h.dw1()) >= 0);
    const r = if (truncIsOdd) arith.sub_128_128x128(r2.dw0(), r2.dw1(), h.dw0(), h.dw1()) else r2;
    // Round the quotient away from zero when r > h/2, or r == h/2 and the
    // truncated quotient is odd: the remainder becomes -(h - r), 0 < h - r < h.
    const twoR = arith.shl_128_128(r.dw0(), r.dw1(), 1);
    const cmp = arith.cmp_int_128x128(twoR.dw0(), twoR.dw1(), h.dw0(), h.dw1());
    if ((cmp > 0) or ((cmp == 0) and truncIsOdd)) {
        return d.decimalFNZ_128(!d.d128_signFlag(x), e, arith.sub_128_128x128(h.dw0(), h.dw1(), r.dw0(), r.dw1()));
    }
    return remResult(d.d128_signFlag(x), e, r);
}
// Divide value/flags coverage — exact, power-of-ten divisor, non-terminating
// round-to-34, the inf/NaN/divByZero dispatch, and divideInteger / remainderTrunc
// / remainderNear — is exhaustively reconciled by the shared Rosetta corpus
// (dectest dqDivide / dqDivideInt / dqRemainder / dqRemainderNear + native
// divide / div1). No standalone tuples here.
