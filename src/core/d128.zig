//! The D128 value (UBD.md §3.2): two i64 limbs `ubdLo64`/`ubdHi64` packing a
//! 49-bit-high coefficient, 14-bit qExp, and sign. Non-finites are coded in
//! reserved high qExp codes with coefficient >= 10^34. This file holds the value
//! type, its field accessors, the classification predicates, and the finite /
//! non-finite factories.
//!
//! Layout (per the Swift reference): top 14 bits qExp, next 1 bit sign, next 49
//! bits coefficient-high; INF/QNAN/SNAN live in reserved high qExp codes.
//!
//! Zig note: signed `<<` that loses/overflows bits is illegal behavior, so the
//! field-packing shifts go through the u64 bit pattern (`shlBits`), mirroring C's
//! `(int64_t)((uint64_t)v << n)`. Arithmetic `>>` (sign-extending) is used as-is.

const std = @import("std");
const prim = @import("../primitive/u128.zig");
const arith = @import("../primitive/u128_arith.zig");
const tables = @import("../primitive/primitive_tables.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const tier0 = @import("../primitive/tier0.zig");
const verify = @import("../verify.zig").verify;

const U128 = prim.U128;
const ushr_64_64 = tier0.ushr_64_64;
const fromLoHi_128_64x64 = arith.fromLoHi_128_64x64;
const isLt_pow10_34_bool_128 = tables.isLt_pow10_34_bool_128;

/// Logical left shift on the bit pattern (C's `(int64_t)((uint64_t)v << n)`).
inline fn shlBits(v: i64, n: u6) i64 {
    return @bitCast(@as(u64, @bitCast(v)) << n);
}

pub const D128 = struct {
    // lo first (D23/D24); the uniform cross-platform field surface.
    ubdLo64: i64,
    ubdHi64: i64,

    pub inline fn new(ubdLo64: i64, ubdHi64: i64) D128 {
        return D128{ .ubdLo64 = ubdLo64, .ubdHi64 = ubdHi64 };
    }

    /// From a packed (qExp<<1 | sign) word (low 15 bits) and a coefficient < 10^34.
    pub inline fn from_qexpsign_coeff(qExpAndSignBit: i64, coeff: U128) D128 {
        verify(ushr_64_64(qExpAndSignBit, 15) == 0, "");
        verify(isLt_pow10_34_bool_128(coeff.dw0(), coeff.dw1()), "");
        return D128{
            .ubdLo64 = coeff.dw0(),
            .ubdHi64 = shlBits(qExpAndSignBit, 49) | coeff.dw1(),
        };
    }

    /// From sign, quantum exponent, and a coefficient < 10^34.
    pub inline fn from_sign_qexp_coeff(sign: bool, qExp: i64, coeff: U128) D128 {
        verify((qExp >= -6176) and (qExp <= 6111), "");
        verify(isLt_pow10_34_bool_128(coeff.dw0(), coeff.dw1()), "");
        const qexp_and_sign = shlBits(qExp, 50) | shlBits(@intFromBool(sign), 49);
        return D128{
            .ubdLo64 = coeff.dw0(),
            .ubdHi64 = qexp_and_sign | coeff.dw1(),
        };
    }

    /// From a signed integer value (qExp 0).
    pub inline fn from_value(value: i64) D128 {
        if (value >= 0) {
            return D128{ .ubdLo64 = value, .ubdHi64 = 0 };
        } else {
            return D128{ .ubdLo64 = -value, .ubdHi64 = shlBits(1, 49) };
        }
    }
};

// MARK: - Field accessors

pub inline fn d128_hi49(x: D128) i64 {
    return x.ubdHi64 & ((@as(i64, 1) << 49) - 1);
}

pub inline fn d128_signBit(x: D128) i64 {
    return ushr_64_64(x.ubdHi64, 49) & 1;
}

pub inline fn d128_signFlag(x: D128) bool {
    return d128_signBit(x) != 0;
}

pub inline fn d128_signMask(x: D128) i64 {
    return shlBits(x.ubdHi64, 14) >> 63;
}

pub inline fn d128_qExp(x: D128) i64 {
    return x.ubdHi64 >> 50;
}

pub inline fn d128_qExpAndSignBit(x: D128) i64 {
    return ushr_64_64(x.ubdHi64, 49);
}

/// The coefficient: ubdLo64 plus the masked coeffHi49 (UBD.md §3.5).
pub inline fn d128_u128(x: D128) U128 {
    return fromLoHi_128_64x64(x.ubdLo64, d128_hi49(x));
}

// MARK: - Lengths and scientific exponent

pub inline fn d128_bitLen(x: D128) i64 {
    return calc.bitLen_int_128(x.ubdLo64, d128_hi49(x));
}

pub inline fn d128_digitLen(x: D128) i64 {
    return calc.digitLen_int_128(x.ubdLo64, d128_hi49(x));
}

// The passed digitLen is recomputed internally (mirrors the Swift overload).
pub fn d128_sciExp_withDigitLen(x: D128, _digitLen: i64) i64 {
    _ = _digitLen;
    const bit_len = calc.bitLen_int_128(x.ubdLo64, d128_hi49(x));
    const digit_len = calc.digitLen_int_128_withBitLen(x.ubdLo64, d128_hi49(x), bit_len);
    return d128_qExp(x) + digit_len + ((-bit_len) >> 63);
}

pub fn d128_sciExp(x: D128) i64 {
    const digit_len = d128_digitLen(x);
    return d128_qExp(x) + digit_len + ((-digit_len) >> 63);
}

// MARK: - Predicates

pub inline fn d128_isNegative(x: D128) bool {
    return d128_signFlag(x);
}

pub inline fn d128_isNonFinite(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 60) == 7;
}

pub inline fn d128_isFinite(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 60) != 7;
}

pub inline fn d128_isFIN(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 60) != 7;
}

// All non-finite values have non-zero coefficient, so only zero-cohort members
// can have a zero significand.
pub inline fn d128_isZER(x: D128) bool {
    return (shlBits(x.ubdHi64, 15) | x.ubdLo64) == 0;
}

pub inline fn d128_isNotZER(x: D128) bool {
    return (shlBits(x.ubdHi64, 15) | x.ubdLo64) != 0;
}

pub inline fn d128_isFNZ(x: D128) bool {
    return d128_isFinite(x) and !d128_isZER(x);
}

pub inline fn d128_isINF(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 59) == 14;
}

pub inline fn d128_isNAN(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 59) == 15;
}

pub inline fn d128_isNotNAN(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 59) != 15;
}

pub inline fn d128_isQNAN(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 58) == 30;
}

pub inline fn d128_isSNAN(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 58) == 31;
}

pub inline fn d128_isNotSNAN(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 58) != 31;
}

pub fn d128_isSubnormal(x: D128) bool {
    return d128_isFNZ(x) and (d128_sciExp_withDigitLen(x, d128_digitLen(x)) < -6143);
}

pub fn d128_isNormal(x: D128) bool {
    return d128_isFNZ(x) and (d128_sciExp_withDigitLen(x, d128_digitLen(x)) >= -6143);
}

pub fn d128_isCanonical(x: D128) bool {
    _ = x;
    return true;
}

pub inline fn bothFinite(x: D128, y: D128) bool {
    return d128_isFIN(x) and d128_isFIN(y);
}

// IEEE 754-2019 §5.7.2 class codes (matching Intel bid128_class 0..9).
pub const CLASS_SIGNALING_NAN: i64 = 0;
pub const CLASS_QUIET_NAN: i64 = 1;
pub const CLASS_NEGATIVE_INFINITY: i64 = 2;
pub const CLASS_NEGATIVE_NORMAL: i64 = 3;
pub const CLASS_NEGATIVE_SUBNORMAL: i64 = 4;
pub const CLASS_NEGATIVE_ZERO: i64 = 5;
pub const CLASS_POSITIVE_ZERO: i64 = 6;
pub const CLASS_POSITIVE_SUBNORMAL: i64 = 7;
pub const CLASS_POSITIVE_NORMAL: i64 = 8;
pub const CLASS_POSITIVE_INFINITY: i64 = 9;

pub fn d128_ieeeClass(x: D128) i64 {
    if (d128_isSNAN(x)) {
        return CLASS_SIGNALING_NAN;
    }
    if (d128_isQNAN(x)) {
        return CLASS_QUIET_NAN;
    }
    if (d128_isINF(x)) {
        return if (d128_isNegative(x)) CLASS_NEGATIVE_INFINITY else CLASS_POSITIVE_INFINITY;
    }
    if (d128_isZER(x)) {
        return if (d128_isNegative(x)) CLASS_NEGATIVE_ZERO else CLASS_POSITIVE_ZERO;
    }
    if (d128_isSubnormal(x)) {
        return if (d128_isNegative(x)) CLASS_NEGATIVE_SUBNORMAL else CLASS_POSITIVE_SUBNORMAL;
    }
    return if (d128_isNegative(x)) CLASS_NEGATIVE_NORMAL else CLASS_POSITIVE_NORMAL;
}

// MARK: - Non-finite factories

const D128_NON_FINITE_BIAS: i64 = 0x1_F000_0000_0000;
const D128_INF_HI64: i64 = 14 << 59;
const D128_NAN_HI64: i64 = 15 << 59;

pub fn d128_infinity(sign: bool) D128 {
    const sign_bit = shlBits(@intFromBool(sign), 49);
    return D128.new(0, D128_INF_HI64 | sign_bit | D128_NON_FINITE_BIAS);
}

pub fn d128_nan_64x64(sign: bool, signaling: bool, payloadDw0: i64, payloadDw1: i64) D128 {
    var payload110_lo: i64 = undefined;
    var payload110_hi: i64 = undefined;
    if (tables.cmp_int_128x128_pow10(payloadDw0, payloadDw1, 33) >= 0) {
        payload110_lo = 0;
        payload110_hi = 0;
    } else {
        payload110_lo = payloadDw0;
        payload110_hi = payloadDw1;
    }
    const payload_lo64 = payload110_lo;
    const payload_hi46 = payload110_hi;
    const payload_hi2 = ushr_64_64(payload_hi46, 44);
    const payload_mid44 = payload_hi46 & ((@as(i64, 1) << 44) - 1);
    const payload_mid44_biased = D128_NON_FINITE_BIAS + payload_mid44;
    verify(payload_mid44_biased < (@as(i64, 1) << 49), "");
    const sign_bit = shlBits(@intFromBool(sign), 49);
    const payload_qbits = shlBits(payload_hi2, 50);
    const snan_bit = shlBits(@intFromBool(signaling), 58);
    const ubd_hi = D128_NAN_HI64 | snan_bit | payload_qbits | sign_bit | payload_mid44_biased;
    return D128.new(payload_lo64, ubd_hi);
}

// Canonical +0 (every field zero) and the payload-0 NaN/Infinity constants, as
// direct field literals (machine-checked against the factories in the tests).
pub const D128_ZERO: D128 = D128{ .ubdLo64 = 0, .ubdHi64 = 0 };
pub const D128_QNAN0: D128 = D128{ .ubdLo64 = 0, .ubdHi64 = D128_NAN_HI64 | D128_NON_FINITE_BIAS };
pub const D128_SNAN0: D128 = D128{ .ubdLo64 = 0, .ubdHi64 = D128_NAN_HI64 | (@as(i64, 1) << 58) | D128_NON_FINITE_BIAS };
pub const D128_POS_INFINITY: D128 = D128{ .ubdLo64 = 0, .ubdHi64 = D128_INF_HI64 | D128_NON_FINITE_BIAS };
pub const D128_NEG_INFINITY: D128 = D128{ .ubdLo64 = 0, .ubdHi64 = D128_INF_HI64 | (@as(i64, 1) << 49) | D128_NON_FINITE_BIAS };

pub fn d128_nanPayload(x: D128) U128 {
    if (!d128_isNAN(x)) {
        return U128{ .v = 0 };
    }
    const ubd_hi = x.ubdHi64;
    const payload_mid44_biased = ubd_hi & ((@as(i64, 1) << 49) - 1);
    verify(payload_mid44_biased >= D128_NON_FINITE_BIAS, "");
    const payload_mid44 = payload_mid44_biased - D128_NON_FINITE_BIAS;
    const payload_hi2 = ushr_64_64(ubd_hi, 50) & 0x03;
    const payload_hi46 = shlBits(payload_hi2, 44) | payload_mid44;
    return fromLoHi_128_64x64(x.ubdLo64, payload_hi46);
}

pub fn d128_quieted(x: D128) D128 {
    verify(d128_isNAN(x), "");
    return D128.new(x.ubdLo64, x.ubdHi64 & ~(@as(i64, 1) << 58));
}

// MARK: - Finite factories

pub fn d128_zero(sign: bool, qExp: i64) D128 {
    const q_clamped = std.math.clamp(qExp, -6176, 6111);
    return D128.from_sign_qexp_coeff(sign, q_clamped, U128{ .v = 0 });
}

pub fn decimalFNZ_128(sign: bool, qExp: i64, coeff: U128) D128 {
    verify((qExp >= -6176) and (qExp <= 6111), "");
    verify(coeff.v != 0, "");
    return D128.from_sign_qexp_coeff(sign, qExp, coeff);
}

// Limb-native FNZ: pack straight from coefficient dwords, no U128 build.
pub fn decimalFNZ_64x64(sign: bool, qExp: i64, dw0: i64, dw1: i64) D128 {
    verify((qExp >= -6176) and (qExp <= 6111), "");
    verify(!arith.isZero_bool_128(dw0, dw1), "");
    verify(isLt_pow10_34_bool_128(dw0, dw1), "");
    const qexp_and_sign = shlBits(qExp, 50) | shlBits(@intFromBool(sign), 49);
    return D128.new(dw0, qexp_and_sign | dw1);
}

pub inline fn d128_bitwiseEQ(x: D128, y: D128) bool {
    return (x.ubdLo64 == y.ubdLo64) and (x.ubdHi64 == y.ubdHi64);
}

pub inline fn d128_fromInt64(n: i64) D128 {
    const mask = n >> 63;
    const abs = (n ^ mask) -% mask;
    const sign_bit = mask & (@as(i64, 1) << 49);
    return D128.new(abs, sign_bit);
}

pub inline fn d128_fromUInt64(u: u64) D128 {
    return D128.new(@bitCast(u), 0);
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "constants match the runtime factories and locked bit patterns" {
    // Machine-check against the factories (the regime forbids assuming a bit pattern, §7).
    try expect(d128_bitwiseEQ(d128_infinity(false), D128_POS_INFINITY));
    try expect(d128_bitwiseEQ(d128_infinity(true), D128_NEG_INFINITY));
    try expect(d128_bitwiseEQ(d128_nan_64x64(false, false, 0, 0), D128_QNAN0));
    try expect(d128_bitwiseEQ(d128_nan_64x64(false, true, 0, 0), D128_SNAN0));
    // Locked hex (cross-port wire layout).
    try expectEqual(@as(i64, @bitCast(@as(u64, 0x7801F00000000000))), D128_QNAN0.ubdHi64);
    try expectEqual(@as(i64, @bitCast(@as(u64, 0x7C01F00000000000))), D128_SNAN0.ubdHi64);
    try expectEqual(@as(i64, @bitCast(@as(u64, 0x7001F00000000000))), D128_POS_INFINITY.ubdHi64);
    try expectEqual(@as(i64, @bitCast(@as(u64, 0x7003F00000000000))), D128_NEG_INFINITY.ubdHi64);
}

test "sign / qExp / coefficient round-trip" {
    // -1.5 → sign 1, coeff 15, qExp -1.
    const x = decimalFNZ_64x64(true, -1, 15, 0);
    try expect(d128_isNegative(x));
    try expectEqual(@as(i64, -1), d128_qExp(x));
    try expectEqual(@as(u128, 15), d128_u128(x).v);
    try expect(d128_isFNZ(x));
    try expect(!d128_isZER(x));
    // A big qExp value and a 34-digit coefficient.
    const coeff = U128{ .v = std.math.pow(u128, 10, 34) - 1 };
    const y = decimalFNZ_128(false, 6111, coeff);
    try expectEqual(@as(i64, 6111), d128_qExp(y));
    try expectEqual(coeff.v, d128_u128(y).v);
    try expect(!d128_isNegative(y));
}

test "zero cohort" {
    const z = d128_zero(false, 0);
    try expect(d128_isZER(z));
    try expect(d128_bitwiseEQ(z, D128_ZERO));
    const nz = d128_zero(true, -5);
    try expect(d128_isZER(nz));
    try expect(d128_isNegative(nz));
    try expectEqual(@as(i64, -5), d128_qExp(nz));
    try expectEqual(CLASS_NEGATIVE_ZERO, d128_ieeeClass(nz));
}

test "class codes and non-finite predicates" {
    try expectEqual(CLASS_QUIET_NAN, d128_ieeeClass(D128_QNAN0));
    try expectEqual(CLASS_SIGNALING_NAN, d128_ieeeClass(D128_SNAN0));
    try expectEqual(CLASS_POSITIVE_INFINITY, d128_ieeeClass(D128_POS_INFINITY));
    try expect(d128_isNAN(D128_QNAN0) and d128_isQNAN(D128_QNAN0) and !d128_isSNAN(D128_QNAN0));
    try expect(d128_isSNAN(D128_SNAN0));
    try expect(d128_isINF(D128_POS_INFINITY) and d128_isNonFinite(D128_POS_INFINITY));
    try expect(!d128_isFinite(D128_QNAN0));
    // A normal finite is positive-normal.
    try expectEqual(CLASS_POSITIVE_NORMAL, d128_ieeeClass(decimalFNZ_64x64(false, 0, 5, 0)));
}

test "nan payload round-trips" {
    const x = d128_nan_64x64(true, false, 0x1234_5678, 0);
    try expect(d128_isQNAN(x) and d128_isNegative(x));
    try expectEqual(@as(u128, 0x1234_5678), d128_nanPayload(x).v);
    // Quieting an sNaN clears the signaling bit.
    const s = d128_nan_64x64(false, true, 7, 0);
    try expect(d128_isSNAN(s));
    try expect(d128_isQNAN(d128_quieted(s)));
}

test "fromInt64 / from_value sign handling" {
    try expect(d128_bitwiseEQ(d128_fromInt64(0), D128_ZERO));
    const neg = d128_fromInt64(-42);
    try expect(d128_isNegative(neg));
    try expectEqual(@as(u128, 42), d128_u128(neg).v);
    const pos = D128.from_value(42);
    try expectEqual(@as(u128, 42), d128_u128(pos).v);
    try expect(!d128_isNegative(pos));
}
