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
            if (ctxnull) |c| return ctx_mod.ctxSignalInexact_ctxnull(c, z);
        }
        return z;
    }

    // Case B: mixed integral + fractional.
    const qr = div_pow10.div_128_pow10_q128res(d.d128_u128(x), fracDigitLen);
    const coeff = arith.fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1);
    const ctxForFinalize: ?*Context = if (suppressInexact) null else ctxnull;
    return finalize.finalize_128_ctxnull(xSign, 0, coeff, qr.residue, rounding, ctxForFinalize);
}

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

// MARK: - convertToInteger64 core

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
                    if (ctxnull) |c| _ = ctx_mod.ctxSignalInexact_ctxnull(c, x);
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
                        if (ctxnull) |c| _ = ctx_mod.ctxSignalInexact_ctxnull(c, x);
                    }
                    return ret;
                }
            }
        }
    }

    _ = ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .CONVERT_NON_FINITE_TO_INTEGER, d.D128_QNAN0);
    return INT64_MIN;
}

pub fn d128_toInt64TiesToEven_ctxnull(x: D128, c: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TIES_TO_EVEN, true, c);
}
pub fn d128_toInt64TiesToAway_ctxnull(x: D128, c: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TIES_TO_AWAY, true, c);
}
pub fn d128_toInt64TowardZero_ctxnull(x: D128, c: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_ZERO, true, c);
}
pub fn d128_toInt64TowardPositive_ctxnull(x: D128, c: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_POSITIVE, true, c);
}
pub fn d128_toInt64TowardNegative_ctxnull(x: D128, c: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_NEGATIVE, true, c);
}
pub fn d128_toInt64TiesToEvenSignalInexact_ctxnull(x: D128, c: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TIES_TO_EVEN, false, c);
}
pub fn d128_toInt64TiesToAwaySignalInexact_ctxnull(x: D128, c: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TIES_TO_AWAY, false, c);
}
pub fn d128_toInt64TowardZeroSignalInexact_ctxnull(x: D128, c: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_ZERO, false, c);
}
pub fn d128_toInt64TowardPositiveSignalInexact_ctxnull(x: D128, c: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_POSITIVE, false, c);
}
pub fn d128_toInt64TowardNegativeSignalInexact_ctxnull(x: D128, c: ?*Context) i64 {
    return d128ConvertToInt64_ctxnull(x, Round.ROUND_TOWARD_NEGATIVE, false, c);
}

// MARK: - Convert to UInt64 (toward zero)

pub fn d128_toUInt64TowardZero_ctxnull(x: D128, ctxnull: ?*Context) u64 {
    const t = d128_roundToIntegralTowardZero(x);
    if (!d128_fitsUInt64(t)) {
        _ = ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .CONVERT_NON_FINITE_TO_INTEGER, d.D128_QNAN0);
        return 0;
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

// MARK: - Range predicates

pub fn d128_fitsInt64(x: D128) bool {
    if (!d.d128_isFinite(x)) return false;
    const lo = d.d128_fromInt64(INT64_MIN);
    const hi = d.d128_fromInt64(INT64_MAX);
    return compare.d128_isLessEqual(lo, x) and compare.d128_isLessEqual(x, hi);
}

pub fn d128_fitsUInt64(x: D128) bool {
    if (!d.d128_isFinite(x)) return false;
    const nonNegative = d.d128_isZER(x) or !d.d128_isNegative(x);
    const hi = d.d128_fromUInt64(UINT64_MAX);
    return nonNegative and compare.d128_isLessEqual(x, hi);
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "round to integral directions" {
    // 2.5 → ties-to-even 2, ties-to-away 3, toward-zero 2, toward-positive 3.
    const x = d.decimalFNZ_64x64(false, -1, 25, 0);
    try expect(d.d128_u128(d128_roundToIntegralTiesToEven(x)).v == 2 and d.d128_qExp(d128_roundToIntegralTiesToEven(x)) == 0);
    try expect(d.d128_u128(d128_roundToIntegralTiesToAway(x)).v == 3);
    try expect(d.d128_u128(d128_roundToIntegralTowardZero(x)).v == 2);
    try expect(d.d128_u128(d128_roundToIntegralTowardPositive(x)).v == 3);
    // -2.5 toward negative → -3.
    const nx = d.decimalFNZ_64x64(true, -1, 25, 0);
    const r = d128_roundToIntegralTowardNegative(nx);
    try expect(d.d128_isNegative(r) and d.d128_u128(r).v == 3);
    // already integral / infinity unchanged.
    try expect(d.d128_bitwiseEQ(d128_roundToIntegral(d.D128_POS_INFINITY), d.D128_POS_INFINITY));
}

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
