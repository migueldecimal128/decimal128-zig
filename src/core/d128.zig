// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! This file holds the D128 value type, its field accessors, the classification
//! predicates, and the finite and non-finite factories.
//!
//! Layout (UBD.md Section 3.2), two 64-bit limbs:
//!   ubdHi64 bits 63..50: qExp (14-bit two's complement, unbiased)
//!   ubdHi64 bit  49:     sign
//!   ubdHi64 bits 48..0:  coeffHi49 (coefficient bits 112..64)
//!   ubdLo64 bits 63..0:  coefficient bits 63..0
//! Finite values have qExp in -6176..6111 and coefficient < 10^34.
//!
//! Non-finite values are coded in qExp values above the finite range:
//!   INF:  qExp == 7168         ushr_64_64(ubdHi64, 59) == 14
//!   QNAN: qExp in 7680..7683   ushr_64_64(ubdHi64, 58) == 30
//!   SNAN: qExp in 7936..7939   ushr_64_64(ubdHi64, 58) == 31
//!   any non-finite:            ushr_64_64(ubdHi64, 60) == 7
//! ubdHi64 bit 58 is the signaling bit. The sign of INF and NAN is the
//! ordinary sign bit (bit 49).
//!
//! Every non-finite value has NON_FINITE_BIAS (0x1_F000_0000_0000, i.e.
//! 0x1F << 44) added to coeffHi49, so its coefficient is >= 0x1F << 108
//! (about 1.006e34), which is > 10^34 (coeffHi49 of 10^34 is
//! 0x1_ED09_BEAD_87C0). Two consequences:
//!   - If a fast-path sum of two coefficients fits in 112 bits, both
//!     operands are finite.
//!   - No non-finite value has a zero coefficient, so coeff == 0 implies
//!     zero.
//!
//! INF has no payload; its coefficient is exactly 0x1F << 108
//! (ubdHi64 = 0x7001_F000_0000_0000 for +INF, 0x7003_F000_0000_0000 for -INF).
//!
//! NAN payloads of up to 33 digits (< 10^33, so 110 bits; see d128_nan_64x64)
//! are split three ways:
//!   payload bits 63..0:    ubdLo64
//!   payload bits 107..64:  added to NON_FINITE_BIAS in coeffHi49
//!   payload bits 109..108: qExp bits 1..0 (ubdHi64 bits 51..50), the payloadQBits
//! so a NAN's qExp is 7680 (QNAN) or 7936 (SNAN) plus its payloadQBits.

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
pub const D128 = extern struct {
    // lo first (D23/D24); the uniform cross-platform field surface.
    // extern, so the out-of-line entries declared callconv(.c) take and return it in
    // two registers each, as C passes its D128. Zig's own convention passes a struct
    // by reference and returns it through memory, which cost the slow entries a frame.
    //
    // An inline fast entry that returns a D128 from several places gives the caller a
    // pointer to one of several temporaries, and the caller copies the result out of
    // it in one 16-byte load just after the two 8-byte stores that wrote it, which
    // misses store forwarding. The fast entries assign one result variable on every
    // path and return it once, so the value stays in two registers, as in C.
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
            .ubdHi64 = (qExpAndSignBit << 49) | coeff.dw1(),
        };
    }

    /// From sign, quantum exponent, and a coefficient < 10^34.
    pub inline fn from_sign_qexp_coeff(sign: bool, qExp: i64, coeff: U128) D128 {
        verify((qExp >= -6176) and (qExp <= 6111), "");
        verify(isLt_pow10_34_bool_128(coeff.dw0(), coeff.dw1()), "");
        const qexp_and_sign = (qExp << 50) | (@as(i64, @intFromBool(sign)) << 49);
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
            return D128{ .ubdLo64 = -value, .ubdHi64 = (@as(i64, 1) << 49) };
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
    return (x.ubdHi64 << 14) >> 63;
}

/// The encoded exponent (quantum) of a finite x.
pub inline fn d128_qExp(x: D128) i64 {
    return x.ubdHi64 >> 50;
}

pub inline fn d128_qExpAndSignBit(x: D128) i64 {
    return ushr_64_64(x.ubdHi64, 49);
}

/// The coefficient as a U128.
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

pub fn d128_sciExp(x: D128) i64 {
    const digit_len = d128_digitLen(x);
    return d128_qExp(x) + digit_len + ((-digit_len) >> 63);
}

// MARK: - Predicates

pub inline fn d128_isSignMinus(x: D128) bool {
    return d128_signFlag(x);
}

/// Whether `x` is infinite or NaN.
pub inline fn d128_isNotFinite(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 60) == 7;
}

pub inline fn d128_isFinite(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 60) != 7;
}

// Whether `x` is zero: a finite value whose coefficient is zero.
pub inline fn d128_isZero(x: D128) bool {
    return ((x.ubdHi64 << 15) | x.ubdLo64) == 0;
}

pub inline fn d128_isNotZero(x: D128) bool {
    return ((x.ubdHi64 << 15) | x.ubdLo64) != 0;
}

pub inline fn d128_isFiniteNonzero(x: D128) bool {
    return d128_isFinite(x) and !d128_isZero(x);
}

pub inline fn d128_isInfinite(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 59) == 14;
}

pub inline fn d128_isNaN(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 59) == 15;
}

pub inline fn d128_isNotNaN(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 59) != 15;
}

pub inline fn d128_isQuietNaN(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 58) == 30;
}

pub inline fn d128_isSignaling(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 58) == 31;
}

pub inline fn d128_isNotSignaling(x: D128) bool {
    return ushr_64_64(x.ubdHi64, 58) != 31;
}

pub fn d128_isSubnormal(x: D128) bool {
    return d128_isFiniteNonzero(x) and (d128_sciExp(x) < -6143);
}

pub fn d128_isNormal(x: D128) bool {
    return d128_isFiniteNonzero(x) and (d128_sciExp(x) >= -6143);
}

/// Whether x is a canonical encoding (IEEE 754-2019 Section 3.5.2).
pub fn d128_isCanonical(x: D128) bool {
    _ = x;
    return true;
}

pub inline fn d128_bothFinite(x: D128, y: D128) bool {
    return d128_isFinite(x) and d128_isFinite(y);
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
    if (d128_isSignaling(x)) {
        return CLASS_SIGNALING_NAN;
    }
    if (d128_isQuietNaN(x)) {
        return CLASS_QUIET_NAN;
    }
    if (d128_isInfinite(x)) {
        return if (d128_isSignMinus(x)) CLASS_NEGATIVE_INFINITY else CLASS_POSITIVE_INFINITY;
    }
    if (d128_isZero(x)) {
        return if (d128_isSignMinus(x)) CLASS_NEGATIVE_ZERO else CLASS_POSITIVE_ZERO;
    }
    if (d128_isSubnormal(x)) {
        return if (d128_isSignMinus(x)) CLASS_NEGATIVE_SUBNORMAL else CLASS_POSITIVE_SUBNORMAL;
    }
    return if (d128_isSignMinus(x)) CLASS_NEGATIVE_NORMAL else CLASS_POSITIVE_NORMAL;
}

// MARK: - Non-finite factories

const D128_NON_FINITE_BIAS: i64 = 0x1_F000_0000_0000;
const D128_INF_HI64: i64 = 14 << 59;
const D128_NAN_HI64: i64 = 15 << 59;

pub fn d128_infinity(sign: bool) D128 {
    const sign_bit = (@as(i64, @intFromBool(sign)) << 49);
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
    const sign_bit = (@as(i64, @intFromBool(sign)) << 49);
    const payload_qbits = (payload_hi2 << 50);
    const snan_bit = (@as(i64, @intFromBool(signaling)) << 58);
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
    if (!d128_isNaN(x)) {
        return U128{ .v = 0 };
    }
    const ubd_hi = x.ubdHi64;
    const payload_mid44_biased = ubd_hi & ((@as(i64, 1) << 49) - 1);
    verify(payload_mid44_biased >= D128_NON_FINITE_BIAS, "");
    const payload_mid44 = payload_mid44_biased - D128_NON_FINITE_BIAS;
    const payload_hi2 = ushr_64_64(ubd_hi, 50) & 0x03;
    const payload_hi46 = (payload_hi2 << 44) | payload_mid44;
    return fromLoHi_128_64x64(x.ubdLo64, payload_hi46);
}

pub fn d128_quieted(x: D128) D128 {
    verify(d128_isNaN(x), "");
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

// Limb-native FNZ: pack the D128 straight from the coefficient dwords, without
// building a U128.
pub fn decimalFNZ_64x64(sign: bool, qExp: i64, dw0: i64, dw1: i64) D128 {
    verify((qExp >= -6176) and (qExp <= 6111), "");
    verify(!arith.isZero_bool_128(dw0, dw1), "");
    verify(isLt_pow10_34_bool_128(dw0, dw1), "");
    const qexp_and_sign = (qExp << 50) | (@as(i64, @intFromBool(sign)) << 49);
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
