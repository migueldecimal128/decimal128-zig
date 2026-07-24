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
const strip_s128sc_128 = @import("../primitive/u128_strip.zig").strip_s128sc_128;
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const U128 = @import("../primitive/u128.zig").U128;
const Flags = @import("flags.zig").Flags;
const toint = @import("d128_to_integral.zig");
const fma = @import("d128_arith_fma.zig");
const add = @import("d128_arith_add.zig");
const sub = @import("d128_arith_sub.zig");
const nc = @import("d128_non_computational.zig");
const cmpMagFnzFnz = @import("d128_arith_compare.zig").cmpMagFnzFnz;
const verify = @import("../verify.zig").verify;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}

// PT fast path: divide by a power of ten. Exact, coefficient-preserving.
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

fn divFnzFnz_rnd_ctx(x: D128, y: D128, resultSign: bool, rounding: Round, ctxnull: ?*Context) D128 {
    const m = d.d128_digitLen(y) - 1;
    const yCoeff = d.d128_u128(y);
    const qPreferred = d.d128_qExp(x) - d.d128_qExp(y);
    if ((yCoeff.dw0() == tables.pow10_128_dw0(m)) and (yCoeff.dw1() == tables.pow10_128_dw1(m))) {
        return divPow10Divisor_rnd_ctx(x, resultSign, qPreferred, m, rounding, ctxnull);
    }

    // CD-width divisor (digitLen(y) <= 4, so m <= 3). Two sub-paths:
    //   (a) integer-exact: cx / cy has remainder 0, so qI already sits at the preferred
    //       exponent as the canonical cohort member -- return it directly, no scale and
    //       no trailing-zero strip. This is the ET band: one 128/64 divide.
    //   (b) inexact: the scaled dividend is exactly 34 + digitLen(y) <= 38 digits, so it
    //       fits 128 bits, and the divisor fits 64 bits -- the whole correctly-rounded
    //       result is a single 128/64 on the scaled numerator. This is the WD/XD
    //       scaled-numerator path (below) narrowed to 128-bit width; it stays 128 bits
    //       throughout rather than widening the dividend to 256 for a full-width divide.
    if (m <= 3) {
        const cx = d.d128_u128(x);
        const qint = divRem_q128r64_128x64(cx.dw0(), cx.dw1(), yCoeff.dw0());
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

pub fn d128_divide_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const resultSign = d.d128_signFlag(x) != d.d128_signFlag(y);
    if (d.bothFinite(x, y)) {
        if (d.d128_isNotZER(x) and d.d128_isNotZER(y)) {
            return divFnzFnz_rnd_ctx(x, y, resultSign, rounding, ctxnull);
        }
        if (d.d128_isZER(x) and d.d128_isZER(y)) {
            return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .DIV_ZERO_BY_ZERO);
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
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .DIV_INF_BY_INF);
    }
    if (d.d128_isINF(y)) {
        return d.d128_zero(resultSign, -6176);
    }
    return d.d128_infinity(resultSign);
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
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .DIV_INT_OVERFLOWS_COEFFICIENT);
    }
    return d.decimalFNZ_128(d.d128_signFlag(q2), 0, mulPow10_128_128(q2.ubdLo64, d.d128_hi49(q2), zQ));
}

pub fn d128_divideInteger_ctxnull(x: D128, y: D128, ctxnull: ?*Context) D128 {
    if (d.bothFinite(x, y)) {
        if (d.d128_isNotZER(x) and d.d128_isNotZER(y)) {
            return divIntFnzFnz_rnd_ctx(x, y, ctxnull);
        }
        const resultSign = d.d128_signFlag(x) != d.d128_signFlag(y);
        if (d.d128_isZER(x) and d.d128_isZER(y)) {
            return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .DIV_ZERO_BY_ZERO);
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
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .DIV_INF_BY_INF);
    }
    if (d.d128_isINF(x)) {
        return d.d128_infinity(resultSign);
    }
    return d.d128_zero(resultSign, 0);
}

pub fn d128_divideInteger(x: D128, y: D128) D128 {
    return d128_divideInteger_ctxnull(x, y, null);
}
pub fn d128_divideInteger_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_divideInteger_ctxnull(x, y, ctx);
}

// MARK: - remainder

const RemTrunc = struct { r: D128, truncIsOdd: bool };

fn remTruncFnzFnz(x: D128, y: D128, ctxnull: ?*Context) RemTrunc {
    // Scratch context: toward-zero rounding, isolated flags.
    var fl = Flags.new();
    var truncCtx = Context.make(Round.ROUND_TOWARD_ZERO, &fl);

    const n1 = d128_divide_ctx(x, y, &truncCtx);

    if (truncCtx.isOverflow()) {
        return .{ .r = ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .DIV_INT_OVERFLOWS_COEFFICIENT), .truncIsOdd = false };
    }
    verify(d.d128_isFIN(n1), "");

    const n = if (d.d128_qExp(n1) < 0) toint.d128_roundToIntegralTowardZeroSignalInexact_ctxnull(n1, &truncCtx) else n1;
    verify(d.d128_qExp(n) >= 0, "");

    // Parity of the unsigned truncated quotient: odd only when qExp==0 and low bit set.
    const truncIsOdd = if (d.d128_isZER(n) or (d.d128_qExp(n) != 0)) false else (n.ubdLo64 & 1) != 0;

    // r = x − n·y via a single-rounding quiet fma(−n, y, x).
    const r1 = fma.d128_fma_tte(nc.d128_negate(n), y, x);

    if (d.d128_isZER(r1)) {
        return .{ .r = d.d128_zero(d.d128_signFlag(x), imin(d.d128_qExp(x), d.d128_qExp(y))), .truncIsOdd = truncIsOdd };
    }
    return .{ .r = r1, .truncIsOdd = truncIsOdd };
}

pub fn d128_remainderTrunc_ctxnull(x: D128, y: D128, ctxnull: ?*Context) D128 {
    if (d.bothFinite(x, y)) {
        if (d.d128_isNotZER(x) and d.d128_isNotZER(y)) {
            return remTruncFnzFnz(x, y, ctxnull).r;
        }
        if (d.d128_isZER(x) and d.d128_isNotZER(y)) {
            return d.d128_zero(d.d128_signFlag(x), imin(d.d128_qExp(x), d.d128_qExp(y)));
        }
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .DIV_BY_ZERO_IN_REMAINDER_OP);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    if (d.d128_isINF(x)) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .INF_NUMERATOR_IN_REMAINDER_OP);
    }
    return x;
}

pub fn d128_remainderTrunc(x: D128, y: D128) D128 {
    return d128_remainderTrunc_ctxnull(x, y, null);
}
pub fn d128_remainderTrunc_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_remainderTrunc_ctxnull(x, y, ctx);
}

fn remainderNearFnzFnz(x: D128, y: D128, ctxnull: ?*Context) D128 {
    const rt = remTruncFnzFnz(x, y, ctxnull);
    const r1 = rt.r;
    if (!d.d128_isFIN(r1)) return r1;
    if (d.d128_isZER(r1)) return r1;

    var fl = Flags.new();
    var truncCtx = Context.make(Round.ROUND_TOWARD_ZERO, &fl);
    const r2 = if (d.d128_signFlag(r1)) add.d128_add_ctx(r1, y, &truncCtx) else sub.d128_subtract_ctx(r1, y, &truncCtx);

    const cmp = cmpMagFnzFnz(r1, r2);
    if ((cmp > 0) or ((cmp == 0) and rt.truncIsOdd)) {
        return r2;
    }
    return r1;
}

pub fn d128_remainderNear_ctxnull(x: D128, y: D128, ctxnull: ?*Context) D128 {
    if (d.bothFinite(x, y)) {
        if (d.d128_isNotZER(x) and d.d128_isNotZER(y)) {
            return remainderNearFnzFnz(x, y, ctxnull);
        }
        if (d.d128_isZER(x) and d.d128_isNotZER(y)) {
            return d.d128_zero(d.d128_signFlag(x), imin(d.d128_qExp(x), d.d128_qExp(y)));
        }
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .DIV_BY_ZERO_IN_REMAINDER_OP);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    if (d.d128_isINF(x)) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .INF_NUMERATOR_IN_REMAINDER_OP);
    }
    return x;
}

pub fn d128_remainderNear(x: D128, y: D128) D128 {
    return d128_remainderNear_ctxnull(x, y, null);
}
pub fn d128_remainderNear_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_remainderNear_ctxnull(x, y, ctx);
}

// Divide value/flags coverage — exact, power-of-ten divisor, non-terminating
// round-to-34, the inf/NaN/divByZero dispatch, and divideInteger / remainderTrunc
// / remainderNear — is exhaustively reconciled by the shared Rosetta corpus
// (dectest dqDivide / dqDivideInt / dqRemainder / dqRemainderNear + native
// divide / div1). No standalone tuples here.
