//! IEEE 754-2019 Section 5.3.3 logB and scaleB, Section 5.7.3 sameQuantum, the
//! quantum-exponent query, and Section 5.3.2 quantize. logB(x) returns the adjusted
//! (scientific) exponent of x as a D128 and signals divisionByZero on a zero; scaleB(x,
//! n) returns x * 10^n. quantize is the one operation here with the _tte / _rnd / _ctx
//! / _rnd_ctxnull ladder.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const finalize = @import("finalize.zig");
const div_pow10 = @import("div_pow10.zig");
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const arith = @import("../primitive/u128_arith.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

const INT64_MIN: i64 = std.math.minInt(i64);

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}
inline fn imax(a: i64, b: i64) i64 {
    return if (a > b) a else b;
}

/// Returns `logB(x)` -- the adjusted (scientific) exponent as a `D128`,
/// following IEEE 754-2019 Section 5.3.3.
///
/// | Input           | Result                                    |
/// |-----------------|-------------------------------------------|
/// | finite non-zero | `D128.from(sciExp)`                 |
/// | +/-0              | -inf, signals `divisionByZero`              |
/// | +/-inf              | +inf                                        |
/// | qNaN            | NaN (propagates, no flag)                 |
/// | sNaN            | NaN, signals `invalidOperation`           |
pub fn d128_logB_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    if (d.d128_isZER(x)) {
        return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, true);
    }
    if (d.d128_isFNZ(x)) {
        return d.d128_fromInt64(d.d128_sciExp(x));
    }
    if (d.d128_isINF(x)) {
        return d.D128_POS_INFINITY;
    }
    return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
}

/// Returns `n * 10^qExp`: n is the signed coefficient and qExp the quantum
/// exponent, as a Parquet or SQL DECIMAL(p, s) value gives them with qExp = -s.
/// Every i64 fits in the 34-digit coefficient, so a qExp in -6176..6111 packs
/// the two fields exactly, keeping qExp as the quantum, and signals nothing. A
/// qExp outside that range gives `scaleB(n, qExp)`: the value rounded in ctx's
/// rounding direction (ties to even when ctxnull is null), with overflow,
/// underflow and inexact signaled as scaleB signals them. A zero n gives +0,
/// never -0.
pub fn d128_fromInt64QExp_ctxnull(n: i64, qExp: i64, ctxnull: ?*Context) D128 {
    // Unsigned arithmetic, so minInt(i64) gives the magnitude 2^63.
    const mask: u64 = @bitCast(n >> 63);
    const magnitude: u64 = (@as(u64, @bitCast(n)) ^ mask) -% mask;
    const signBit: u64 = mask & (@as(u64, 1) << 49);
    if (qExp >= -6176 and qExp <= 6111) {
        return D128.new(@bitCast(magnitude), @bitCast((@as(u64, @bitCast(qExp)) << 50) | signBit));
    }
    return d128_scaleB_ctxnull(D128.new(@bitCast(magnitude), @bitCast(signBit)), qExp, ctxnull);
}

/// Returns `x * 10^pow10Delta`, rounded as needed within `ctx`.
///
/// Equivalent to IEEE 754-2019 Section 5.3.3 `scaleB`.
///
/// Infinities pass through unchanged; sNaNs signal `invalid_operation`.
pub fn d128_scaleB_ctxnull(x: D128, pow10Delta: i64, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        const pow10DeltaCapped = imax(imin(pow10Delta, 100000), -100000);
        const qNew = d.d128_qExp(x) + pow10DeltaCapped;
        const rounding: Round = if (ctxnull) |c| c.round else Round.ROUND_TIES_TO_EVEN;
        if (rounding.code == Round.ROUND_05_UP.code) {
            // Cold route: toward zero, then fix the last digit (round05_up.zig).
            var local = Flags.new();
            var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
            const t = finalize.finalize_128_ctxnull(d.d128_signFlag(x), qNew, d.d128_u128(x), residue.RESIDUE_EXACT, Round.ROUND_TOWARD_ZERO, &tz);
            return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
        }
        return finalize.finalize_128_ctxnull(d.d128_signFlag(x), qNew, d.d128_u128(x), residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    if (d.d128_isINF(x)) {
        return x;
    }
    return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
}

/// Returns `true` if `x` and `other` share the same *quantum* (same
/// encoded exponent `qExp`), per IEEE 754-2019 Section 5.7.3.
///
/// Two values have the same quantum when their exponents are identical
/// after encoding, regardless of whether their numerical values are
/// equal. For non-finite values: two infinities share a quantum; a NaN
/// shares a quantum only with another NaN.
pub fn d128_isSameQuantum(x: D128, other: D128) bool {
    if (d.d128_isFIN(x)) {
        return d.d128_isFIN(other) and (d.d128_qExp(x) == d.d128_qExp(other));
    }
    if (d.d128_isINF(x)) {
        return d.d128_isINF(other);
    }
    return d.d128_isNAN(other);
}

/// The quantum (encoded exponent) of a finite x. A non-finite x signals
/// invalidOperation and returns the minimum integer as a sentinel.
pub fn d128_quantumInt_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    if (d.d128_isFIN(x)) {
        return d.d128_qExp(x);
    }
    _ = ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .QUANTUM_OF_NON_FINITE, x);
    return INT64_MIN;
}

/// Returns `x` rescaled to the quantum (encoded exponent) of `y`, per
/// IEEE 754-2019 Section 5.3.2 `quantize`.
///
/// The numerical value of `x` is rounded -- under `ctx`'s rounding -- to the
/// exponent of `y`, keeping the sign of `x`. Moving to a *finer* quantum
/// (`qExp(y) < qExp(x)`) appends zeros and is always exact; moving to
/// a *coarser* quantum rounds and may signal `inexact`.
///
/// | Inputs                          | Result                              |
/// |---------------------------------|-------------------------------------|
/// | both finite, fits in 34 digits  | value of `x` at `qExp(y)`           |
/// | both finite, needs > 34 digits  | NaN, signals `invalidOperation`     |
/// | both +/-inf                         | +/-inf with the sign of `x`             |
/// | exactly one +/-inf                  | NaN, signals `invalidOperation`     |
/// | any NaN                         | propagated NaN (sNaN => invalid)     |
///
/// `quantize` never signals `overflow` or `underflow`: the target exponent
/// comes from a valid operand, and the coefficient either shrinks (coarser)
/// or is checked against precision up front (finer).
///
/// `_rnd_ctxnull` is the canonical body (rounding as a value, sink optional);
/// the `_tte` / `_rnd` / `_ctx` rungs below forward into it -- the same factoring
/// as `d128_divide_*` (D128ArithDiv). `quantize` is the sole rounding op with a
/// `_rnd` form; the non-rounding neighbours (scaleB/logB/...) keep bare `_ctxnull`.
pub fn d128_quantize_tte(x: D128, y: D128) D128 {
    return d128_quantize_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_quantize_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_quantize_rnd_ctxnull(x, y, rnd, null);
}
pub fn d128_quantize_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_quantize_rnd_ctxnull(x, y, ctx.round, ctx);
}

/// quantize(x, y): x rescaled to the quantum (encoded exponent) of y, keeping
/// x's sign (IEEE 754-2019 Section 5.3.2). The general body.
pub fn d128_quantize_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_quantize_rnd_ctxnull(x, y, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    const xInf = d.d128_isINF(x);
    const yInf = d.d128_isINF(y);
    if (xInf or yInf) {
        if (xInf and yInf) {
            return d.d128_infinity(d.d128_signFlag(x));
        }
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .QUANTIZE_EXACTLY_ONE_OPERAND_IS_INFINITE, d.D128_QNAN0);
    }

    const sign = d.d128_signFlag(x);
    const qTarget = d.d128_qExp(y);
    const coeff = d.d128_u128(x);

    if (arith.isZero_bool_128(coeff.dw0(), coeff.dw1())) {
        return d.d128_zero(sign, qTarget);
    }

    const delta = d.d128_qExp(x) - qTarget;
    if (delta == 0) {
        return x;
    }
    if (delta > 0) {
        if (calc.digitLen_int_128(coeff.dw0(), coeff.dw1()) + delta > 34) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .QUANTIZE_RESULT_WOULD_EXCEED_PRECISION, d.D128_QNAN0);
        }
        const scaled = mulPow10_128_128(coeff.dw0(), coeff.dw1(), delta);
        return finalize.finalize_128_ctxnull(sign, qTarget, scaled, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    const qr = div_pow10.div_128_pow10_checked_q128res(coeff, -delta);
    const reduced = arith.fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1);
    return finalize.finalize_128_ctxnull(sign, qTarget, reduced, qr.residue, rounding, ctxnull);
}
