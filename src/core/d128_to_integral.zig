//! roundToIntegral (all five directions, quiet + signalInexact + ctx forms), the
//! convertToInteger64 / UInt64 family, and the range predicates fitsInt64 /
//! fitsUInt64. Signed dword arithmetic in the conversion wraps (explicit `*%` /
//! `-%` / `+%`), matching the C's -fwrapv reliance.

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
const arith = @import("../primitive/u128_arith.zig");
const U128 = @import("../primitive/u128.zig").U128;
const verify = @import("../verify.zig").verify;

const INT64_MIN: i64 = std.math.minInt(i64);
const INT64_MAX: i64 = std.math.maxInt(i64);
const UINT64_MAX: u64 = std.math.maxInt(u64);

inline fn shl1(v: i64) i64 {
    return @bitCast(@as(u64, @bitCast(v)) << 1);
}

// MARK: - roundToIntegral core

pub fn d128_roundToIntegral(x: D128) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null, true);
}
pub fn d128_roundToIntegral_rnd(x: D128, rounding: Round) D128 {
    return roundToIntegral128_ctxnull(x, rounding, null, true);
}

// IEEE 754-2019 §5.3.1 spec-name forwarders (quiet).
pub fn d128_roundToIntegralTiesToEven(x: D128) D128 {
    return d128_roundToIntegral_rnd(x, Round.ROUND_TIES_TO_EVEN);
}
pub fn d128_roundToIntegralTiesToAway(x: D128) D128 {
    return d128_roundToIntegral_rnd(x, Round.ROUND_TIES_TO_AWAY);
}
pub fn d128_roundToIntegralTowardZero(x: D128) D128 {
    return d128_roundToIntegral_rnd(x, Round.ROUND_TOWARD_ZERO);
}
pub fn d128_roundToIntegralTowardPositive(x: D128) D128 {
    return d128_roundToIntegral_rnd(x, Round.ROUND_TOWARD_POSITIVE);
}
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

pub fn d128_roundToIntegralTiesToEvenSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TIES_TO_EVEN, ctxnull, false);
}
pub fn d128_roundToIntegralTiesToAwaySignalInexact_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TIES_TO_AWAY, ctxnull, false);
}
pub fn d128_roundToIntegralTowardZeroSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TOWARD_ZERO, ctxnull, false);
}
pub fn d128_roundToIntegralTowardPositiveSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TOWARD_POSITIVE, ctxnull, false);
}
pub fn d128_roundToIntegralTowardNegativeSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return roundToIntegral128_ctxnull(x, Round.ROUND_TOWARD_NEGATIVE, ctxnull, false);
}
pub fn d128_roundToIntegralSignalInexact(x: D128, ctx: *Context) D128 {
    return roundToIntegral128_ctxnull(x, ctx.round, ctx, false);
}

pub fn roundToIntegral128_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context, suppressInexact: bool) D128 {
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    if (!d.d128_isFIN(x) or d.d128_qExp(x) >= 0) {
        return x;
    }
    const xSign = d.d128_signFlag(x);
    if (d.d128_isZER(x)) {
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
        if (!suppressInexact) {
            if (ctxnull) |c| {
                return ctx_mod.ctxSignalInexact_ctxnull(c, z);
            }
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

pub fn d128_toInt64TiesToEven_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TIES_TO_EVEN, true, ctxnull);
}
pub fn d128_toInt64TiesToAway_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TIES_TO_AWAY, true, ctxnull);
}
pub fn d128_toInt64TowardZero_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_ZERO, true, ctxnull);
}
pub fn d128_toInt64TowardPositive_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_POSITIVE, true, ctxnull);
}
pub fn d128_toInt64TowardNegative_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_NEGATIVE, true, ctxnull);
}
pub fn d128_toInt64TiesToEvenSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TIES_TO_EVEN, false, ctxnull);
}
pub fn d128_toInt64TiesToAwaySignalInexact_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TIES_TO_AWAY, false, ctxnull);
}
pub fn d128_toInt64TowardZeroSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_ZERO, false, ctxnull);
}
pub fn d128_toInt64TowardPositiveSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_POSITIVE, false, ctxnull);
}
pub fn d128_toInt64TowardNegativeSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_NEGATIVE, false, ctxnull);
}

pub fn d128ConvertToInt64_ctxnull(x: D128, rounding: Round, suppressInexact: bool, ctxnull: ?*Context) i64 {
    if (d.d128_isFIN(x)) {
        const signMask = d.d128_signMask(x); // 0 or −1
        const sign = d.d128_signFlag(x);
        const qExp = d.d128_qExp(x);
        const dw0 = x.ubdLo64;

        if (d.d128_isZER(x)) {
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
                const ret: i64 = if (!roundUp) 0 else (shl1(signMask) | 1); // 0→1, −1→−1
                if (!suppressInexact) {
                    if (ctxnull) |c| {
                        _ = ctx_mod.ctxSignalInexact_ctxnull(c, x);
                    }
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
                    if (!suppressInexact and (qr.residue != residue.RESIDUE_EXACT)) {
                        if (ctxnull) |c| {
                            _ = ctx_mod.ctxSignalInexact_ctxnull(c, x);
                        }
                    }
                    return ret;
                }
            }
        }
    }

    _ = ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .CONVERT_NON_FINITE_TO_INTEGER, d.D128_QNAN0);
    return INT64_MIN;
}

pub fn d128_fitsInt64(x: D128) bool {
    if (!d.d128_isFinite(x)) {
        return false;
    }
    const lo = d.d128_fromInt64(INT64_MIN);
    const hi = d.d128_fromInt64(INT64_MAX);
    return compare.d128_isLessEqual(lo, x) and compare.d128_isLessEqual(x, hi);
}

pub fn d128_fitsUInt64(x: D128) bool {
    if (!d.d128_isFinite(x)) {
        return false;
    }
    const nonNegative = d.d128_isZER(x) or !d.d128_isNegative(x);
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

// Rounds `x` to an integral value in `rounding`'s direction, then requires the
// result to lie in `[0, UInt64.max]`. Rounding first makes the range test exact
// and *direction-dependent*: e.g. a value in `(-1, 0]` rounds to `0` (valid)
// while `-0.7` toward-negative rounds to `-1` (invalid), and `2^64 - 0.5` fits
// toward-zero but overflows toward-positive.
pub fn d128ConvertToUInt64_ctxnull(x: D128, rounding: Round, suppressInexact: bool, ctxnull: ?*Context) u64 {
    // Round to integral QUIETLY in the requested direction (no flags yet), then
    // range-check the rounded result. NaN/infinity survive rounding as
    // non-finite and are rejected by `fitsUInt64`, so the out-of-range branch is
    // the single INVALID signal (an sNaN is quieted here without a separate
    // signal — the invalid it deserves is raised below). IEEE mutual exclusion:
    // inexact is NEVER raised on the invalid path.
    const t = d128_roundToIntegral_rnd(x, rounding);
    if (!d128_fitsUInt64(t)) {
        _ = ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .CONVERT_NON_FINITE_TO_INTEGER, d.D128_QNAN0);
        return 0;
    }
    // In range. For the `Exact` variants, signal `inexact` iff a fraction was
    // discarded — i.e. the integral result differs in value from the operand.
    // `isEqual` compares values (not cohorts), so `5.00 -> 5` is exact.
    if (!suppressInexact) {
        if (ctxnull) |c| {
            if (!compare.d128_isEqual(t, x)) {
                _ = ctx_mod.ctxSignalInexact_ctxnull(c, x);
            }
        }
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

pub fn d128_toUInt64TiesToEven_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TIES_TO_EVEN, true, ctxnull);
}
pub fn d128_toUInt64TiesToAway_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TIES_TO_AWAY, true, ctxnull);
}
pub fn d128_toUInt64TowardZero_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TOWARD_ZERO, true, ctxnull);
}
pub fn d128_toUInt64TowardPositive_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TOWARD_POSITIVE, true, ctxnull);
}
pub fn d128_toUInt64TowardNegative_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TOWARD_NEGATIVE, true, ctxnull);
}
pub fn d128_toUInt64TiesToEvenSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TIES_TO_EVEN, false, ctxnull);
}
pub fn d128_toUInt64TiesToAwaySignalInexact_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TIES_TO_AWAY, false, ctxnull);
}
pub fn d128_toUInt64TowardZeroSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TOWARD_ZERO, false, ctxnull);
}
pub fn d128_toUInt64TowardPositiveSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TOWARD_POSITIVE, false, ctxnull);
}
pub fn d128_toUInt64TowardNegativeSignalInexact_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    return d128ConvertToUInt64_ctxnull(x, Round.ROUND_TOWARD_NEGATIVE, false, ctxnull);
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

// roundToIntegral (all five directions + already-integral / infinity passthrough)
// value coverage is reconciled by the shared Rosetta corpus (dectest dqToIntegral
// + native roundintegral_ctx / roundintegral_quiet). Retained below: the int
// conversions and fits predicates, kept per the punchlist as deferred-dedup
// residuals (no corpus op).

test "convert to int64" {
    try expectEqual(@as(i64, 42), d128_toInt64TowardZero_ctxnull(d.decimalFNZ_64x64(false, 0, 42, 0), null));
    try expectEqual(@as(i64, -7), d128_toInt64TowardZero_ctxnull(d.decimalFNZ_64x64(true, 0, 7, 0), null));
    try expectEqual(@as(i64, 500), d128_toInt64TowardZero_ctxnull(d.decimalFNZ_64x64(false, 2, 5, 0), null)); // 5e2 = 500
    try expectEqual(@as(i64, 2), d128_toInt64TiesToEven_ctxnull(d.decimalFNZ_64x64(false, -1, 25, 0), null)); // 2.5→2
    // NaN → INT64_MIN + invalid.
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    try expectEqual(INT64_MIN, d128_toInt64TowardZero_ctxnull(d.D128_QNAN0, &ctx));
    try expect(ctx.isSet(.INVALID_OPERATION));
}

test "fits predicates and uint64 convert" {
    try expect(d128_fitsInt64(d.decimalFNZ_64x64(false, 0, 100, 0)));
    try expect(!d128_fitsInt64(d.D128_POS_INFINITY));
    try expect(!d128_fitsUInt64(d.decimalFNZ_64x64(true, 0, 1, 0))); // negative
    try expectEqual(@as(u64, 123), d128_toUInt64TowardZero_ctxnull(d.decimalFNZ_64x64(false, 0, 123, 0), null));
}
