// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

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
const primitive_tables = @import("../primitive/primitive_tables.zig");
const U128 = @import("../primitive/u128.zig").U128;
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
    if (d.d128_isZero(x)) {
        return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, true);
    }
    if (d.d128_isFiniteNonzero(x)) {
        return d.d128_fromInt64(d.d128_sciExp(x));
    }
    if (d.d128_isInfinite(x)) {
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
    if (d.d128_isFinite(x)) {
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
    if (d.d128_isInfinite(x)) {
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
    if (d.d128_isFinite(x)) {
        return d.d128_isFinite(other) and (d.d128_qExp(x) == d.d128_qExp(other));
    }
    if (d.d128_isInfinite(x)) {
        return d.d128_isInfinite(other);
    }
    return d.d128_isNaN(other);
}

/// The quantum (encoded exponent) of a finite x. A non-finite x signals
/// invalidOperation and returns the minimum integer as a sentinel.
pub fn d128_quantumInt_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    if (d.d128_isFinite(x)) {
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
/// `d128_quantize_rnd_ctxnull` is the one-word entry (rounding as a value, sink
/// optional), inline in the caller as the add and multiply entries are; the
/// `_tte` / `_rnd` / `_ctx` rungs below forward into it, and every case it does
/// not take goes out of line to `d128_quantize_slow_rnd_ctxnull`. `quantize` is the
/// sole rounding op with a `_rnd` form; the non-rounding neighbours
/// (scaleB/logB/...) keep bare `_ctxnull`.
pub inline fn d128_quantize_tte(x: D128, y: D128) D128 {
    return d128_quantize_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}
pub inline fn d128_quantize_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_quantize_rnd_ctxnull(x, y, rnd, null);
}
pub inline fn d128_quantize_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_quantize_rnd_ctxnull(x, y, ctx.round, ctx);
}

/// quantize(x, y), its one-word entry inline in the caller as the add and multiply
/// entries are. It takes x finite with a coefficient below 2^64 (which excludes the
/// non-finite values, whose coefficient bits are set), y finite at a quantum of
/// -6143 or more (so the result cannot be subnormal), and a change of quantum of
/// at most 19 digits. To a coarser quantum the coefficient is divided by 10^k with
/// one reciprocal multiply and rounded in the direction given, inexact signaled
/// when digits are dropped; to a finer one it is multiplied by 10^k when the
/// product stays below 2^112, so below 10^34. Round05Up and every other case go to
/// d128_quantize_slow_rnd_ctxnull.
pub inline fn d128_quantize_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const qTarget = d.d128_qExp(y);
    const delta = d.d128_qExp(x) - qTarget;
    // One result variable, one return (see D128).
    var z: D128 = undefined;
    out: {
        if (d.d128_hi49(x) == 0 and qTarget >= -6143 and @as(u64, @bitCast(delta +% 19)) <= 38) {
            const sign = d.d128_signFlag(x);
            const c: u64 = @bitCast(x.ubdLo64);
            if (delta < 0) {
                const k = -delta;
                const dk: u64 = @bitCast(primitive_tables.pow10_128_dw0(k));
                const m = mul64x64(c >> @intCast(k), primitive_tables.recip5_64_m(k));
                var q: u64 = @as(u64, @truncate(m >> 64)) >> @intCast(primitive_tables.recip5_64_s(k));
                const r = c -% q *% dk;
                const half = dk >> 1;
                const up = switch (rounding.code) {
                    0 => r > half or (r == half and (q & 1) != 0), // ROUND_TIES_TO_EVEN
                    1 => r >= half and r != 0, // ROUND_TIES_TO_AWAY
                    2 => false, // ROUND_TOWARD_ZERO
                    3 => r != 0 and !sign, // ROUND_TOWARD_POSITIVE
                    4 => r != 0 and sign, // ROUND_TOWARD_NEGATIVE
                    5 => r != 0, // ROUND_AWAY_FROM_ZERO
                    else => {
                        z = d128_quantize_slow_rnd_ctxnull(x, y, rounding, ctxnull);
                        break :out;
                    },
                };
                q += @intFromBool(up); // q <= (2^64 - 1) / 10 + 1: no carry out of the word
                if (r != 0) {
                    if (ctxnull) |ctx| ctx.flags.set(.INEXACT);
                }
                z = D128.from_sign_qexp_coeff(sign, qTarget, arith.fromLoHi_128_64x64(@bitCast(q), 0));
                break :out;
            }
            const pw = mul64x64(c, @bitCast(primitive_tables.pow10_128_dw0(delta)));
            if ((pw >> 112) == 0) {
                z = D128.from_sign_qexp_coeff(sign, qTarget, U128{ .v = pw });
                break :out;
            }
        }
        z = d128_quantize_slow_rnd_ctxnull(x, y, rounding, ctxnull);
    }
    return z;
}

/// quantize(x, y), out of line: every case the one-word entry does not take. Both
/// operands finite and y's exponent 1 to 34 places above x's -- a computed value
/// rounded to its unit -- is decided by an exact division by 10^d
/// (quantizeCoarser_ctxnull); the rest is the general body's.
pub noinline fn d128_quantize_slow_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) callconv(.c) D128 {
    if (rounding.code != Round.ROUND_05_UP.code and d.d128_isFinite(x) and d.d128_isFinite(y)) {
        const qTarget = d.d128_qExp(y);
        const dd = qTarget - d.d128_qExp(x);
        if (@as(u64, @bitCast(dd -% 1)) < 34) {
            return quantizeCoarser_ctxnull(x, qTarget, dd, rounding, ctxnull);
        }
    }
    return d128_quantize_general_rnd_ctxnull(x, y, rounding, ctxnull);
}

/// The general body of quantize, with no coarser-quantum path: what
/// d128_quantize_slow_rnd_ctxnull falls back on, and what tests compare it with.
pub fn d128_quantize_general_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) callconv(.c) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_quantize_general_rnd_ctxnull(x, y, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isNaN(x) or d.d128_isNaN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    const xInf = d.d128_isInfinite(x);
    const yInf = d.d128_isInfinite(y);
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

// MARK: - Quantize to a coarser quantum

/// floor((2^128 - 1) / 10^k), 0 <= k <= 38, low word then high word.
/// quantize_coarser_test.zig recomputes them.
pub const RECIP10_128 = [78]u64{
    0xffffffffffffffff, 0xffffffffffffffff, // k = 0
    0x9999999999999999, 0x1999999999999999, // k = 1
    0x28f5c28f5c28f5c2, 0x028f5c28f5c28f5c, // k = 2
    0x9db22d0e56041893, 0x004189374bc6a7ef, // k = 3
    0x295e9e1b089a0275, 0x00068db8bac710cb, // k = 4
    0x84230fcf80dc3372, 0x0000a7c5ac471b47, // k = 5
    0x8d36b4c7f3493858, 0x000010c6f7a0b5ed, // k = 6
    0xf485787a6520ec08, 0x000001ad7f29abca, // k = 7
    0x1873bf3f70834acd, 0x0000002af31dc461, // k = 8
    0xb5a52cb98b405447, 0x000000044b82fa09, // k = 9
    0x5ef6eadf5ab9a207, 0x000000006df37f67, // k = 10
    0xbcb24aafef78f69a, 0x000000000afebff0, // k = 11
    0x12dea11197f27f0f, 0x0000000001197998, // k = 12
    0x68497681c2650cb4, 0x00000000001c25c2, // k = 13
    0x70d42573603d4e12, 0x000000000002d093, // k = 14
    0xbe7b9d58566c87ce, 0x000000000000480e, // k = 15
    0xaca5f6226f0ada61, 0x0000000000000734, // k = 16
    0x77aa3236a4b44909, 0x00000000000000b8, // k = 17
    0x725dd1d243aba0e7, 0x0000000000000012, // k = 18
    0xd83c94fb6d2ac34a, 0x0000000000000001, // k = 19
    0x2f394219248446ba, 0x0000000000000000, // k = 20
    0x04b8ed0283a6d3df, 0x0000000000000000, // k = 21
    0x0078e480405d7b96, 0x0000000000000000, // k = 22
    0x000c16d9a0095928, 0x0000000000000000, // k = 23
    0x0001357c299a88ea, 0x0000000000000000, // k = 24
    0x00001ef2d0f5da7d, 0x0000000000000000, // k = 25
    0x00000318481895d9, 0x0000000000000000, // k = 26
    0x0000004f3a68dbc8, 0x0000000000000000, // k = 27
    0x00000007ec3daf94, 0x0000000000000000, // k = 28
    0x00000000cad2f7f5, 0x0000000000000000, // k = 29
    0x0000000014484bfe, 0x0000000000000000, // k = 30
    0x0000000002073acc, 0x0000000000000000, // k = 31
    0x000000000033ec47, 0x0000000000000000, // k = 32
    0x000000000005313a, 0x0000000000000000, // k = 33
    0x00000000000084ec, 0x0000000000000000, // k = 34
    0x0000000000000d4a, 0x0000000000000000, // k = 35
    0x0000000000000154, 0x0000000000000000, // k = 36
    0x0000000000000022, 0x0000000000000000, // k = 37
    0x0000000000000003, 0x0000000000000000, // k = 38
};

pub const QR128 = struct { q0: u64, q1: u64, r0: u64, r1: u64 };

/// q = floor(c / 10^k) and r = c mod 10^k, exactly, for a 128-bit c (words c0
/// low, c1 high) and 0 <= k <= 38.
///
/// With m_k = floor((2^128 - 1) / 10^k) (RECIP10_128) the estimate
/// floor(c * m_k / 2^128) is q or q - 1, so one comparison of the candidate
/// remainder with 10^k corrects it. For k >= 20, m_k fits one word and so does
/// the quotient (below 2^128/10^20 < 2^62); for k <= 19, 10^k fits one word and
/// so does the remainder.
pub inline fn divPow10Recip_128(c0: u64, c1: u64, k: i64) QR128 {
    const ku: usize = @intCast(k);
    const m0 = RECIP10_128[2 * ku];
    const m1 = RECIP10_128[2 * ku + 1];
    const d0: u64 = @bitCast(primitive_tables.pow10_128_dw0(k));
    const d1: u64 = @bitCast(primitive_tables.pow10_128_dw1(k));
    if (m1 == 0) {
        const h0: u64 = @truncate(mul64x64(c0, m0) >> 64);
        const p1 = mul64x64(c1, m0);
        const l1 = @as(u64, @truncate(p1)) +% h0;
        var q: u64 = @as(u64, @truncate(p1 >> 64)) +% @intFromBool(l1 < h0);
        const pq = mul64x64(q, d0);
        const pl: u64 = @truncate(pq);
        const ph: u64 = @as(u64, @truncate(pq >> 64)) +% q *% d1;
        var rl = c0 -% pl;
        var rh = c1 -% ph -% @intFromBool(c0 < pl);
        if (rh > d1 or (rh == d1 and rl >= d0)) {
            q += 1;
            const b: u64 = @intFromBool(rl < d0);
            rl -%= d0;
            rh = rh -% d1 -% b;
        }
        return .{ .q0 = q, .q1 = 0, .r0 = rl, .r1 = rh };
    }
    // m_k * c, both two words: the top two words of the 256-bit product.
    const p00 = mul64x64(c0, m0);
    const p01 = mul64x64(c0, m1);
    const p10 = mul64x64(c1, m0);
    const p11 = mul64x64(c1, m1);
    // The middle column only for its carries, then the upper two.
    const mid = (p00 >> 64) + @as(u64, @truncate(p01)) + @as(u64, @truncate(p10));
    var q: u128 = p11 + (p01 >> 64) + (p10 >> 64) + (mid >> 64);
    const q0: u64 = @truncate(q);
    const q1: u64 = @truncate(q >> 64);
    const pq = mul64x64(q0, d0);
    const pl: u64 = @truncate(pq);
    const ph: u64 = @as(u64, @truncate(pq >> 64)) +% q1 *% d0;
    var rl = c0 -% pl;
    const rh = c1 -% ph -% @intFromBool(c0 < pl);
    if (rh != 0 or rl >= d0) {
        q += 1;
        rl -%= d0;
    }
    return .{ .q0 = @truncate(q), .q1 = @truncate(q >> 64), .r0 = rl, .r1 = 0 };
}

inline fn mul64x64(a: u64, b: u64) u128 {
    return @as(u128, a) * @as(u128, b);
}

/// quantize(x, y) for a finite x and a finite y whose exponent qTarget is d
/// places above x's, 1 <= d <= 34, in any direction but Round05Up: the
/// coefficient loses its d lowest digits, rounded in the direction, and the
/// result takes y's exponent and x's sign.
///
/// Nothing else can happen. The quotient is below 10^(34-d) <= 10^33, so the
/// rounded coefficient is below 10^34 and needs no trimming, and qTarget is the
/// exponent of a valid operand, so the result cannot overflow or underflow: no
/// digit count and no finalize. A zero x gives the zero of x's sign at qTarget,
/// as the general body does. Inexact is signaled on ctxnull when the discarded
/// digits are not zero. The remainder is exact, so half of 10^d (10^d is even)
/// decides the nearest directions with one comparison.
fn quantizeCoarser_ctxnull(x: D128, qTarget: i64, dd: i64, rounding: Round, ctxnull: ?*Context) D128 {
    const sign = d.d128_signFlag(x);
    const c0: u64 = @bitCast(x.ubdLo64);
    const c1: u64 = @bitCast(d.d128_hi49(x));
    var q0: u64 = undefined;
    var q1: u64 = undefined;
    var r0: u64 = undefined;
    var r1: u64 = undefined;
    var h0: u64 = undefined;
    var h1: u64 = undefined;
    if (c1 == 0 and dd <= 19) {
        // One word: the entry's exact division, (c >> d) times the reciprocal
        // of 5^d (RECIP5_64), not a hardware divide.
        const p: u64 = @bitCast(primitive_tables.pow10_128_dw0(dd));
        const m = mul64x64(c0 >> @intCast(dd), primitive_tables.recip5_64_m(dd));
        q0 = @as(u64, @truncate(m >> 64)) >> @intCast(primitive_tables.recip5_64_s(dd));
        q1 = 0;
        r0 = c0 - q0 * p;
        r1 = 0;
        h0 = p >> 1;
        h1 = 0;
    } else {
        const qr = divPow10Recip_128(c0, c1, dd);
        q0 = qr.q0;
        q1 = qr.q1;
        r0 = qr.r0;
        r1 = qr.r1;
        const p0: u64 = @bitCast(primitive_tables.pow10_128_dw0(dd));
        const p1: u64 = @bitCast(primitive_tables.pow10_128_dw1(dd));
        h0 = p0 >> 1 | p1 << 63;
        h1 = p1 >> 1;
    }
    const nonzero = (r0 | r1) != 0;
    const above = r1 > h1 or (r1 == h1 and r0 > h0);
    const half = r1 == h1 and r0 == h0;
    const up = switch (rounding.code) {
        0 => above or (half and (q0 & 1) != 0), // ROUND_TIES_TO_EVEN
        1 => above or half, // ROUND_TIES_TO_AWAY
        2 => false, // ROUND_TOWARD_ZERO
        3 => nonzero and !sign, // ROUND_TOWARD_POSITIVE
        4 => nonzero and sign, // ROUND_TOWARD_NEGATIVE
        else => nonzero, // ROUND_AWAY_FROM_ZERO
    };
    q0 +%= @intFromBool(up);
    q1 += @intFromBool(q0 < @intFromBool(up));
    const z = D128.from_sign_qexp_coeff(sign, qTarget, arith.fromLoHi_128_64x64(@bitCast(q0), @bitCast(q1)));
    if (nonzero) {
        if (ctxnull) |ctx| return ctx_mod.ctxSignalInexact_ctxnull(ctx, z);
    }
    return z;
}
