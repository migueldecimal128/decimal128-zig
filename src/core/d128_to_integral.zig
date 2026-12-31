// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 5.3.1 roundToIntegral{*} and Section 5.4.1 convertToInteger{*}
//! for i64 and u64, plus the range predicates fitsInt64 / fitsUInt64.
//! roundToIntegral comes in all five directions, each as a quiet form (no flags), a
//! _ctx form, and a SignalInexact form that raises inexact when the result differs from
//! the operand; in the shared body, suppressInexact tells them apart. The i64
//! out-of-range / non-finite sentinel is std.math.minInt(i64) (the Intel bid128_to_int64_*
//! convention).
//!
//! In Zig: signed dword arithmetic in the conversion wraps through the explicit *% / -% /
//! +% operators (C relies on -fwrapv instead).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const needsRoundUp = @import("round.zig").needsRoundUp;
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const finalize = @import("finalize.zig");
const div_pow10 = @import("div_pow10.zig");
const compare = @import("d128_arith_compare.zig");
const tables = @import("../primitive/primitive_tables.zig");
const tte = @import("finalize_tte.zig");
const arith = @import("../primitive/u128_arith.zig");
const U128 = @import("../primitive/u128.zig").U128;
const verify = @import("../verify.zig").verify;
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

const INT64_MIN: i64 = std.math.minInt(i64);
const INT64_MAX: i64 = std.math.maxInt(i64);
const UINT64_MAX: u64 = std.math.maxInt(u64);

// MARK: - roundToIntegral core

/// Returns the integral value with the same sign as `x`, rounded
/// using `tiesToEven`. Equivalent to `roundToIntegral_rnd(.ROUND_TIES_TO_EVEN)`.
///
/// IEEE 754-2019 Section 5.3.1 `roundToIntegralTiesToEven`.
pub fn d128_roundToIntegral(x: D128) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null, true);
}
/// Returns the integral value with the same sign as `x`, rounded
/// in the given direction. No exception flags are raised.
///
/// This is the "value" form of IEEE 754-2019 Section 5.3.1
/// `roundToIntegralTiesToEven` etc.; the "exact" form (which signals
/// `inexact`) is available on `Context`.
pub fn d128_roundToIntegral_rnd(x: D128, rounding: Round) D128 {
    return roundToIntegral128_ctxnull(x, rounding, null, true);
}

// IEEE 754-2019 Section 5.3.1 `roundToIntegralTiesToEven`.
pub fn d128_roundToIntegralTiesToEven(x: D128) D128 {
    return d128_roundToIntegral_rnd(x, Round.ROUND_TIES_TO_EVEN);
}
/// IEEE 754-2019 Section 5.3.1 `roundToIntegralTiesToAway`.
pub fn d128_roundToIntegralTiesToAway(x: D128) D128 {
    return d128_roundToIntegral_rnd(x, Round.ROUND_TIES_TO_AWAY);
}
/// IEEE 754-2019 Section 5.3.1 `roundToIntegralTowardZero`.
pub fn d128_roundToIntegralTowardZero(x: D128) D128 {
    return d128_roundToIntegral_rnd(x, Round.ROUND_TOWARD_ZERO);
}
/// IEEE 754-2019 Section 5.3.1 `roundToIntegralTowardPositive`.
pub fn d128_roundToIntegralTowardPositive(x: D128) D128 {
    return d128_roundToIntegral_rnd(x, Round.ROUND_TOWARD_POSITIVE);
}
/// IEEE 754-2019 Section 5.3.1 `roundToIntegralTowardNegative`.
pub fn d128_roundToIntegralTowardNegative(x: D128) D128 {
    return d128_roundToIntegral_rnd(x, Round.ROUND_TOWARD_NEGATIVE);
}

pub fn d128_roundToIntegralTiesToEven_ctx(x: D128, ctx: *Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TIES_TO_EVEN, ctx, true);
}
pub fn d128_roundToIntegralTiesToAway_ctx(x: D128, ctx: *Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TIES_TO_AWAY, ctx, true);
}
pub fn d128_roundToIntegralTowardZero_ctx(x: D128, ctx: *Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TOWARD_ZERO, ctx, true);
}
pub fn d128_roundToIntegralTowardPositive_ctx(x: D128, ctx: *Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TOWARD_POSITIVE, ctx, true);
}
pub fn d128_roundToIntegralTowardNegative_ctx(x: D128, ctx: *Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TOWARD_NEGATIVE, ctx, true);
}

/// IEEE 754-2019 Section 5.3.1 `roundToIntegralExact` under `tiesToEven`,
/// exposed here as `roundToIntegralTiesToEvenSignalInexact`.
pub fn d128_roundToIntegralTiesToEvenSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TIES_TO_EVEN, ctxnull, false);
}
/// IEEE 754-2019 Section 5.3.1 `roundToIntegralExact` under `tiesToAway`,
/// exposed here as `roundToIntegralTiesToAwaySignalInexact`.
pub fn d128_roundToIntegralTiesToAwaySignalInexact_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TIES_TO_AWAY, ctxnull, false);
}
/// IEEE 754-2019 Section 5.3.1 `roundToIntegralExact` under `towardZero`,
/// exposed here as `roundToIntegralTowardZeroSignalInexact`.
pub fn d128_roundToIntegralTowardZeroSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TOWARD_ZERO, ctxnull, false);
}
/// IEEE 754-2019 Section 5.3.1 `roundToIntegralExact` under `towardPositive`,
/// exposed here as `roundToIntegralTowardPositiveSignalInexact`.
pub fn d128_roundToIntegralTowardPositiveSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TOWARD_POSITIVE, ctxnull, false);
}
/// IEEE 754-2019 Section 5.3.1 `roundToIntegralExact` under `towardNegative`,
/// exposed here as `roundToIntegralTowardNegativeSignalInexact`.
pub fn d128_roundToIntegralTowardNegativeSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TOWARD_NEGATIVE, ctxnull, false);
}
/// IEEE 754-2019 Section 5.3.1 `roundToIntegralExact`, exposed here as
/// `roundToIntegralSignalInexact`. Rounds to integral using the
/// supplied context's ambient rounding direction and signals
/// `inexact` when the result differs from `x`.
pub fn d128_roundToIntegralSignalInexact(x: D128, ctx: *Context) D128 {
    return roundToIntegral128_ctxnull(x, ctx.round, ctx, false);
}

/// Round `x` to an integral value in the given direction.
///
/// - Parameters:
///   - x: The operand. May be any `D128` (finite, zero, infinity, NaN).
///   - rounding: The rounding direction to apply.
///   - ctx: If non-nil, flags are signaled into `ctx.flags`.
///     If nil, no flags are signaled (Quiet).
///   - suppressInexact: If `true`, the `inexact` flag is not raised even
///     when rounding discards non-zero fractional digits. Matches the
///     IEEE 754-2019 Section 5.3.1 distinction between `roundToIntegral{Rule}`
///     (no inexact signal) and the `Exact` variants (signals inexact).
/// - Returns: The rounded integral value, preserving the sign of `x`.
///
/// NaN propagation honors signaling NaNs: when `ctx` is provided, an sNaN
/// operand raises `invalidOperation` and the quieted NaN is returned;
/// under Quiet, the same quieting happens but no flag is set.
///
/// Non-finite inputs and inputs that are already integral (`qExp >= 0`)
/// are returned unchanged.
pub inline fn roundToIntegral128_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context, suppressInexact: bool) D128 {
    if (roundToIntegralDirect(x, rounding, ctxnull, suppressInexact)) |z| {
        return z;
    }
    return roundToIntegralGeneral(x, rounding, ctxnull, suppressInexact);
}

/// floor(2^128 / 10^k) for k in [20, 34]: one word. The padding (zero) is unused.
const RTI_RECIP10_WIDE = [16]u64{
    0x2f394219248446ba, 0x04b8ed0283a6d3df, 0x0078e480405d7b96, 0x000c16d9a0095928,
    0x0001357c299a88ea, 0x00001ef2d0f5da7d, 0x00000318481895d9, 0x0000004f3a68dbc8,
    0x00000007ec3daf94, 0x00000000cad2f7f5, 0x0000000014484bfe, 0x0000000002073acc,
    0x000000000033ec47, 0x000000000005313a, 0x00000000000084ec, 0,
};

/// The direct path: a finite x with k = -qExp fraction digits is divided by 10^k once,
/// and the quotient rounded by comparing the remainder with half of 10^k. No digit
/// count and no general finalize: the result is at exponent 0 and below 10^33 + 1, so
/// it never overflows or needs a second rounding. A one-word coefficient with k <= 19
/// divides by the reciprocal multiply of the inline quantize (recip5_64); a two-word
/// one with k <= 34 by one word of floor(2^128 / 10^k) (k >= 20) or by
/// divRemPow10_recip128. Past those, the coefficient (below 2^64 or 10^34) is under
/// half of 10^k, so the quotient is 0 and only the directed roundings can make it 1.
/// An integral finite x is returned unchanged. Round05Up and the specials are not
/// taken here: roundToIntegralGeneral takes them.
inline fn roundToIntegralDirect(x: D128, rounding: Round, ctxnull: ?*Context, suppressInexact: bool) ?D128 {
    if (!d.d128_isFinite(x)) {
        return null;
    }
    const qExp = d.d128_qExp(x);
    if (qExp >= 0) {
        return x;
    }
    const k = -qExp;
    const sign = d.d128_signFlag(x);
    const c0: u64 = @bitCast(x.ubdLo64);
    const c1: u64 = @bitCast(d.d128_hi49(x));
    var q0: u64 = 0;
    var q1: u64 = 0;
    var above = false; // the remainder against half of 10^k
    var half = false;
    var nz = (c0 | c1) != 0; // the remainder is nonzero
    if (c1 == 0 and k <= 19) {
        const dk = tte.p10lo(k);
        q0 = tte.mul64(c0 >> @intCast(k), tables.recip5_64_m(k)).hi >> @intCast(tables.recip5_64_s(k));
        const r = c0 -% q0 *% dk;
        above = r > (dk >> 1);
        half = r == (dk >> 1);
        nz = r != 0;
    } else if (c1 != 0 and k <= 34) {
        const d0 = tte.p10lo(k);
        const d1 = tte.p10hi(k);
        var r0: u64 = undefined;
        var r1: u64 = undefined;
        if (k >= 20) {
            // m = floor(2^128 / 10^k) is one word, the quotient below 2^128 / 10^20 <
            // 2^62, and the estimate floor(c * m / 2^128) is the quotient or one less
            // (c < 2^113, so c * (2^128 / 10^k - m) < 2^128): one correction.
            const m = RTI_RECIP10_WIDE[@intCast((k - 20) & 15)];
            const h00 = tte.mul64(c0, m).hi;
            const p10 = tte.mul64(c1, m);
            q0 = p10.hi +% tte.add64(p10.lo, h00, 0).c;
            const p = tte.mul64(q0, d0);
            const ph = p.hi +% q0 *% d1;
            var s0 = tte.sub64(c0, p.lo, 0);
            var s1 = tte.sub64(c1, ph, s0.c);
            const lt0 = tte.sub64(s0.v, d0, 0);
            const lt = tte.sub64(s1.v, d1, lt0.c).c;
            const ge = lt ^ 1; // 1 when the remainder reaches 10^k
            q0 +%= ge;
            s0 = tte.sub64(s0.v, d0 & (0 -% ge), 0);
            s1 = tte.sub64(s1.v, d1 & (0 -% ge), s0.c);
            r0 = s0.v;
            r1 = s1.v;
        } else {
            const qr = tte.divRemPow10_recip128(c0, c1, k);
            q0 = qr.q0;
            q1 = qr.q1;
            r0 = qr.r0;
            r1 = qr.r1;
        }
        const h0 = (d0 >> 1) | (d1 << 63);
        const h1 = d1 >> 1;
        above = r1 > h1 or (r1 == h1 and r0 > h0);
        half = r1 == h1 and r0 == h0;
        nz = (r0 | r1) != 0;
    }
    const up = switch (rounding.code) {
        0 => above or (half and (q0 & 1) != 0), // ROUND_TIES_TO_EVEN
        1 => above or half, // ROUND_TIES_TO_AWAY
        2 => false, // ROUND_TOWARD_ZERO
        3 => nz and !sign, // ROUND_TOWARD_POSITIVE
        4 => nz and sign, // ROUND_TOWARD_NEGATIVE
        5 => nz, // ROUND_AWAY_FROM_ZERO
        else => return null,
    };
    const t = tte.add64(q0, @intFromBool(up), 0);
    q0 = t.v;
    q1 +%= t.c;
    if (nz and !suppressInexact) {
        if (ctxnull) |ctx| {
            ctx.flags.set(.INEXACT);
        }
    }
    return D128.from_sign_qexp_coeff(sign, 0, arith.fromLoHi_128_64x64(@bitCast(q0), @bitCast(q1)));
}

/// The rest: Round05Up and the specials (the direct path takes every finite x in the
/// other directions).
noinline fn roundToIntegralGeneral(x: D128, rounding: Round, ctxnull: ?*Context, suppressInexact: bool) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig). The
        // fix needs the inexact flag even when the caller suppresses it.
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = roundToIntegral128_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz, false);
        const r = round05Up.round05Up_fromTowardZero(t, local.isSet(.INEXACT));
        if (suppressInexact) {
            local.clear(.INEXACT);
        }
        round05Up.round05Up_mergeFlags_ctxnull(&local, ctxnull);
        return r;
    }
    if (d.d128_isNaN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    if (!d.d128_isFinite(x) or d.d128_qExp(x) >= 0) {
        return x;
    }
    const xSign = d.d128_signFlag(x);
    if (d.d128_isZero(x)) {
        return d.d128_zero(xSign, 0);
    }

    const xDigitLen = d.d128_digitLen(x);
    const fracDigitLen = -d.d128_qExp(x);

    // Case A: |x| < 1 → zero or ±1.
    if (fracDigitLen >= xDigitLen) {
        var res: Residue = undefined;
        if (fracDigitLen > xDigitLen) {
            res = residue.RESIDUE_LT_HALF;
        } else {
            const xU128 = d.d128_u128(x);
            res = residue.residueFromDecadeWithDigitLen_128(xU128.dw0(), xU128.dw1(), xDigitLen);
            verify(res != residue.RESIDUE_EXACT, "");
        }
        const roundUp = needsRoundUp(rounding, xSign, false, res);
        const z = if (roundUp) d.decimalFNZ_64x64(xSign, 0, 1, 0) else d.d128_zero(xSign, 0);
        if (!suppressInexact and (ctxnull != null)) {
            return ctx_mod.ctxSignalInexact_ctxnull(ctxnull.?, z);
        }
        return z;
    }

    // Case B: mixed integral + fractional.
    const qr = div_pow10.div_128_pow10_q128res(d.d128_u128(x), fracDigitLen);
    const coeff = arith.fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1);
    const ctxForFinalize: ?*Context = if (suppressInexact) null else ctxnull;
    return finalize.finalize_128_ctxnull(xSign, 0, coeff, qr.residue, rounding, ctxForFinalize);
}

// MARK: - convertToInteger64 core

/// IEEE 754-2019 Section 5.4.1 `convertToIntegerTiesToEven`.
pub fn d128_toInt64TiesToEven_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TIES_TO_EVEN, true, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerTiesToAway`.
pub fn d128_toInt64TiesToAway_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TIES_TO_AWAY, true, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerTowardZero`.
pub fn d128_toInt64TowardZero_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_ZERO, true, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerTowardPositive`.
pub fn d128_toInt64TowardPositive_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_POSITIVE, true, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerTowardNegative`.
pub fn d128_toInt64TowardNegative_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_NEGATIVE, true, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerExactTiesToEven`.
pub fn d128_toInt64TiesToEvenSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TIES_TO_EVEN, false, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerExactTiesToAway`.
pub fn d128_toInt64TiesToAwaySignalInexact_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TIES_TO_AWAY, false, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerExactTowardZero`.
pub fn d128_toInt64TowardZeroSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_ZERO, false, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerExactTowardPositive`.
pub fn d128_toInt64TowardPositiveSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_POSITIVE, false, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerExactTowardNegative`.
pub fn d128_toInt64TowardNegativeSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_NEGATIVE, false, ctxnull);
}

/// `convertToInteger` (signed) in any rounding direction, including the GDAS
/// extensions that have no IEEE 754 named operation (round-up, round-05up).
pub fn d128_toInt64_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, rounding, true, ctxnull);
}
/// `convertToIntegerExact` (signed) in any rounding direction.
pub fn d128_toInt64SignalInexact_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, rounding, false, ctxnull);
}

/// Core implementation for all decimal-to-i64 conversions.
///
/// Implements the IEEE 754-2019 `convertToInteger` family for signed
/// 64-bit integers. The invalid sentinel `i64.min` matches Intel's
/// `bid128_to_int64_*` convention.
///
/// - Parameters:
///   - x: The operand.
///   - rounding: Round mode applied when `x` has a fractional part.
///   - suppressInexact: If `true`, the `inexact` flag is not raised even
///     when rounding discards non-zero fractional digits (used by the
///     non-`Exact` IEEE 754 variants). `invalidOperation` is always
///     raised regardless of this flag.
///   - ctx: If non-nil, flags are accumulated into `ctx.flags`. If nil,
///     no flags are signaled (Quiet).
/// - Returns: The converted `i64`, or `i64.min` if `x` is NaN,
///   infinite, or out of range.
pub fn d128ConvertToInt64_ctxnull(x: D128, rounding: Round, suppressInexact: bool, ctxnull: ?*Context) i64 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: round to an integral value in round-05up, then convert
        // that value, which is exact. A value that rounds out of range is
        // invalid only, so the rounding step's inexact is dropped then.
        var local = Flags.new();
        var c05 = Context.make(Round.ROUND_05_UP, &local);
        const t = roundToIntegral128_ctxnull(x, Round.ROUND_05_UP, &c05, false);
        var conv = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &conv);
        const r = d128ConvertToInt64_ctxnull(t, Round.ROUND_TOWARD_ZERO, true, &tz);
        if (conv.isSet(.INVALID_OPERATION)) {
            round05Up.round05Up_mergeFlags_ctxnull(&conv, ctxnull);
            return r;
        }
        if (suppressInexact) {
            local.clear(.INEXACT);
        }
        round05Up.round05Up_mergeFlags_ctxnull(&local, ctxnull);
        return r;
    }
    if (d.d128_isFinite(x)) {
        const signMask = d.d128_signMask(x); // 0 or −1
        const sign = d.d128_signFlag(x);
        const qExp = d.d128_qExp(x);
        const dw0 = x.ubdLo64;

        if (d.d128_isZero(x)) {
            return 0;
        }

        if (qExp == 0) {
            const coeff = d.d128_u128(x);
            if (arith.cmp_int_128x128(coeff.dw0(), coeff.dw1(), 0, 1) < 0) { // coeff < 2^64
                const w0 = coeff.dw0();
                if (w0 >= 0) {
                    return (w0 ^ signMask) -% signMask;
                }
                if (w0 == INT64_MIN and sign) {
                    return INT64_MIN;
                }
            }
        } else if (qExp > 0) {
            const digitLen = d.d128_digitLen(x);
            if (digitLen + qExp <= 19) {
                const scaled = dw0 *% tables.pow10_128_dw0(qExp);
                if (scaled >= 0) {
                    return (scaled ^ signMask) -% signMask;
                }
            }
        } else {
            const xDigitLen = d.d128_digitLen(x);
            const fracDigitLen = -qExp;

            if (fracDigitLen >= xDigitLen) {
                var res: Residue = undefined;
                if (fracDigitLen > xDigitLen) {
                    res = residue.RESIDUE_LT_HALF;
                } else {
                    const xU128 = d.d128_u128(x);
                    res = residue.residueFromDecadeWithDigitLen_128(xU128.dw0(), xU128.dw1(), xDigitLen);
                    verify(res != residue.RESIDUE_EXACT, "");
                }
                const roundUp = needsRoundUp(rounding, sign, false, res);
                const ret: i64 = if (!roundUp) 0 else ((signMask << 1) | 1); // 0→1, −1→−1
                if (!suppressInexact and (ctxnull != null)) {
                    _ = ctx_mod.ctxSignalInexact_ctxnull(ctxnull.?, x);
                }
                return ret;
            }

            const intDigitLen = xDigitLen - fracDigitLen;
            if (intDigitLen <= 19) {
                const qr = div_pow10.div_128_pow10_q128res(d.d128_u128(x), fracDigitLen);
                verify(qr.quotDw1 == 0, "");
                const r0Initial = qr.quotDw0;
                const isOdd = (r0Initial & 1) != 0;
                const roundUp = needsRoundUp(rounding, sign, isOdd, qr.residue);
                const r0 = if (roundUp) r0Initial +% 1 else r0Initial;

                if (r0 >= 0 or (r0 == INT64_MIN and sign)) {
                    const ret = (r0 ^ signMask) -% signMask;
                    if ((!suppressInexact and (qr.residue != residue.RESIDUE_EXACT)) and (ctxnull != null)) {
                        _ = ctx_mod.ctxSignalInexact_ctxnull(ctxnull.?, x);
                    }
                    return ret;
                }
            }
        }
    }

    _ = ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .CONVERT_NON_FINITE_TO_INTEGER, d.D128_QNAN0);
    return INT64_MIN;
}

/// `true` iff `x` is finite and `i64.min <= x <= i64.max`.
pub fn d128_fitsInt64(x: D128) bool {
    if (!d.d128_isFinite(x)) {
        return false;
    }
    const lo = d.d128_fromInt64(INT64_MIN);
    const hi = d.d128_fromInt64(INT64_MAX);
    return compare.d128_isLessEqual(lo, x) and compare.d128_isLessEqual(x, hi);
}

/// `true` iff `x` is finite, non-negative in value, and `x <= u64.max`.
/// Non-negativity is `isZero || !isNegative` (cheap bit tests -- no compare
/// against a constructed zero), so negative zero (`-0`) fits (it converts to
/// `0`); only a negative *nonzero* value is rejected.
pub fn d128_fitsUInt64(x: D128) bool {
    if (!d.d128_isFinite(x)) {
        return false;
    }
    const nonNegative = d.d128_isZero(x) or !d.d128_isSignMinus(x);
    const hi = d.d128_fromUInt64(UINT64_MAX);
    return nonNegative and compare.d128_isLessEqual(x, hi);
}

// MARK: - Convert to UInt64 (all five directions, quiet + signalInexact)
//
// The unsigned counterpart of the signed convertToInteger family, mirroring it
// one-to-one: a directed form per rounding direction plus a `SignalInexact`
// (IEEE 754-2019 §5.4.1 "Exact") twin for each. Naming follows the Intel libbid
// op surface:
//   bid128_to_uint64_rnint   -> toUInt64TiesToEven
//   bid128_to_uint64_rninta  -> toUInt64TiesToAway
//   bid128_to_uint64_int     -> toUInt64TowardZero
//   bid128_to_uint64_ceil    -> toUInt64TowardPositive
//   bid128_to_uint64_floor   -> toUInt64TowardNegative
//   bid128_to_uint64_xrnint  -> toUInt64TiesToEvenSignalInexact
//   ... and similarly for the other four "x"-prefixed (exact) variants.
//
// On invalid range (NaN, infinity, a negative value whose rounded magnitude is
// >= 1, or a magnitude >= 2^64) the result is `0` and `invalidOperation` is
// raised (matching Intel's bid128_to_uint64_* sentinel convention).

// IEEE 754-2019 Section 5.4.1 `convertToInteger` for unsigned 64-bit integers.
//
// Rounds `x` to an integral value in `rounding`'s direction, then requires the
// result to lie in `[0, u64.max]`. Rounding first makes the range test
// exact and *direction-dependent*: e.g. a value in `(-1, 0]` rounds to `0`
// (valid) while `-0.7` toward-negative rounds to `-1` (invalid), and
// `2^64 - 0.5` fits toward-zero but overflows toward-positive.
//
// - Parameters:
//   - x: The operand.
//   - rounding: Round mode applied when `x` has a fractional part.
//   - suppressInexact: If `true`, `inexact` is not raised even when rounding
//     discards a non-zero fraction (the non-`Exact` IEEE 754 variants).
//     `invalidOperation` is always raised on the out-of-range/non-finite path,
//     and -- matching IEEE's mutual exclusion -- `inexact` is never raised there.
//   - ctxnull: If non-nil, flags accumulate into `ctxnull.flags`; if nil, no
//     flags are signaled (Quiet).
// - Returns: The converted `u64`, or `0` if `x` is NaN, infinite, or out of
//   range.
pub fn d128ConvertToUInt64_ctxnull(x: D128, rounding: Round, suppressInexact: bool, ctxnull: ?*Context) u64 {
    // Round to integral QUIETLY in the requested direction (no flags yet), then
    // range-check the rounded result. NaN/infinity survive rounding as
    // non-finite and are rejected by `fitsUInt64`, so the out-of-range branch is
    // the single INVALID signal (an sNaN is quieted here without a separate
    // signal — the invalid it deserves is raised below). IEEE mutual exclusion:
    // inexact is NEVER raised on the invalid path.
    // Round-05up needs no route of its own here: d128_roundToIntegral_rnd routes
    // it, and every later step is exact.
    const t = d128_roundToIntegral_rnd(x, rounding);
    if (!d128_fitsUInt64(t)) {
        _ = ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .CONVERT_NON_FINITE_TO_INTEGER, d.D128_QNAN0);
        return 0;
    }
    // In range. For the `Exact` variants, signal `inexact` iff a fraction was
    // discarded — i.e. the integral result differs in value from the operand.
    // `isEqual` compares values (not cohorts), so `5.00 -> 5` is exact.
    if (!suppressInexact and (ctxnull != null) and !compare.d128_isEqual(t, x)) {
        _ = ctx_mod.ctxSignalInexact_ctxnull(ctxnull.?, x);
    }
    const cu = d.d128_u128(t);
    const qExp = d.d128_qExp(t);
    // A zero coefficient is zero at any exponent, and a zero can carry a large
    // qExp (e.g. 0E+100) that fitsUInt64 still accepts -> short-circuit before
    // scaling, since pow10_128_dw0 is only defined over the coefficient's digit
    // range. A NONZERO value that fitsUInt64 has qExp <= 19, always in range.
    if (cu.dw0() == 0 and cu.dw1() == 0) {
        return 0;
    }
    const mag: u64 = if (qExp == 0) @bitCast(cu.dw0()) else @as(u64, @bitCast(cu.dw0())) *% @as(u64, @bitCast(tables.pow10_128_dw0(qExp)));
    return mag;
}

/// IEEE 754-2019 Section 5.4.1 `convertToIntegerTiesToEven` (unsigned).
pub fn d128_toUInt64TiesToEven_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TIES_TO_EVEN, true, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerTiesToAway` (unsigned).
pub fn d128_toUInt64TiesToAway_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TIES_TO_AWAY, true, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerTowardZero` (unsigned).
///
/// Truncate `x` toward zero to a `u64`; `0` + `invalidOperation` when NaN,
/// infinite, negative (magnitude >= 1), or `>= 2^64`.
pub fn d128_toUInt64TowardZero_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TOWARD_ZERO, true, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerTowardPositive` (unsigned).
pub fn d128_toUInt64TowardPositive_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TOWARD_POSITIVE, true, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerTowardNegative` (unsigned).
pub fn d128_toUInt64TowardNegative_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TOWARD_NEGATIVE, true, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerExactTiesToEven` (unsigned).
pub fn d128_toUInt64TiesToEvenSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TIES_TO_EVEN, false, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerExactTiesToAway` (unsigned).
pub fn d128_toUInt64TiesToAwaySignalInexact_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TIES_TO_AWAY, false, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerExactTowardZero` (unsigned).
pub fn d128_toUInt64TowardZeroSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TOWARD_ZERO, false, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerExactTowardPositive` (unsigned).
pub fn d128_toUInt64TowardPositiveSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TOWARD_POSITIVE, false, ctxnull);
}
/// IEEE 754-2019 Section 5.4.1 `convertToIntegerExactTowardNegative` (unsigned).
pub fn d128_toUInt64TowardNegativeSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TOWARD_NEGATIVE, false, ctxnull);
}

/// `convertToInteger` (unsigned) in any rounding direction, including the GDAS
/// extensions that have no IEEE 754 named operation (round-up, round-05up).
pub fn d128_toUInt64_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, rounding, true, ctxnull);
}
/// `convertToIntegerExact` (unsigned) in any rounding direction.
pub fn d128_toUInt64SignalInexact_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, rounding, false, ctxnull);
}
