// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! BID (Binary Integer Decimal) encode/decode for decimal128, plus a decimal64-BID
//! decode (d128_from_bid64).
//!
//! Unlike DPD, BID stores the coefficient as a plain
//! binary integer in the trailing significand T, with the top 3 coefficient
//! bits encoded in the G combination field. There is no declet encoding.
//!
//! 128-bit BID layout (IEEE 754-2019 Section 3.5.2):
//!   bit 127:    sign
//!   bits 126..110: 17-bit G combination field (encodes biased exponent + top
//!                  3 bits of coefficient, or non-finite tag)
//!   bits 109..0:  110-bit trailing significand T
//!
//! Combination field encoding:
//!   G[0:1]  = 00,01,10        Case A: exponent MSBs in G[0:9], MSD bits in G[10:12]
//!   G[0:3]  = 1100,1101,1110  Case B: exponent MSBs in G[2:11], MSD bits = 100<G12>
//!   G[0:4]  = 11110           Infinity
//!   G[0:4]  = 11111           NaN (G[5] = signaling flag)
//!
//! In Zig: left-shift packing goes through the u64 bit pattern (the sign bit lands at
//! bit 63).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const tier0 = @import("../primitive/tier0.zig");
const arith = @import("../primitive/u128_arith.zig");
const U128 = @import("../primitive/u128.zig").U128;
const verify = @import("../verify.zig").verify;

const ushr_64_64 = tier0.ushr_64_64;

const QTINY_NEG_6176: i64 = -6176;
const QMAX_6111: i64 = 6111;

const COEFF_MAX_HI: i64 = 0x0001ED09BEAD87C0; // 10^34 - 1, hi
const COEFF_MAX_LO: i64 = 0x378D8E63FFFFFFFF; // 10^34 - 1, lo
const PAYLOAD_MAX_HI: i64 = 0x0000314DC6448D93; // 10^33 - 1, hi
const PAYLOAD_MAX_LO: i64 = 0x38C15B09FFFFFFFF; // 10^33 - 1, lo
const COEFF64_MAX: i64 = 9999999999999999; // 10^16 - 1
const PAYLOAD64_MAX: i64 = 999999999999999; // 10^15 - 1

// MARK: - Encode

/// Encodes a `D128` value into its 128-bit BID representation.
///
/// The high 64 bits hold the sign, 17-bit combination field G, and upper 46 bits
/// of the 110-bit trailing significand T. The low 64 bits hold the lower 64 bits
/// of T.
pub fn bid128Encode(dd: D128) U128 {
    var coeff: U128 = undefined;
    if (d.d128_isFinite(dd)) {
        coeff = d.d128_u128(dd);
    } else if (d.d128_isNaN(dd)) {
        coeff = d.d128_nanPayload(dd);
    } else {
        verify(d.d128_isInfinite(dd), "");
        coeff = U128{ .v = 0 };
    }

    const coeffHi64 = coeff.dw1();
    const mostSigBits3 = ushr_64_64(coeffHi64, 110 - 64) & 0x07;

    const signCombo = encodeSignAndGCombinationFieldBid128(dd, mostSigBits3);

    const significandHi46 = coeffHi64 & ((@as(i64, 1) << (110 - 64)) - 1);
    const bidHi = signCombo | significandHi46;
    const bidLo = coeff.dw0();

    return arith.fromLoHi_128_64x64(bidLo, bidHi);
}

/// Encodes the BID-128 sign bit and 17-bit G combination field, returning them
/// positioned in the upper 18 bits of an `i64` (sign in bit 63, G in bits 62..46).
///
/// For finite values, G encodes the biased exponent (14 bits) shifted left by 3
/// and OR'd with the top 3 coefficient bits.
/// For Infinity / NaN, G uses the reserved patterns.
fn encodeSignAndGCombinationFieldBid128(dd: D128, mostSigBits3: i64) i64 {
    const signBitLong = (d.d128_signBit(dd) << 63);
    var gCombinationField: i64 = undefined;

    if (d.d128_isFinite(dd)) {
        const qExp = d.d128_qExp(dd);
        verify((qExp >= QTINY_NEG_6176) and (qExp <= QMAX_6111), "");
        const biasedQExp = qExp - QTINY_NEG_6176; // bias 6176
        verify((biasedQExp & 0x3000) != 0x3000, "");
        gCombinationField = (biasedQExp << 3) | mostSigBits3;
    } else if (d.d128_isInfinite(dd)) {
        gCombinationField = 0x1E << 12; // G[0:4] = 11110
    } else {
        verify(d.d128_isNaN(dd), "");
        gCombinationField = if (d.d128_isSignaling(dd)) 0x3F << 11 else 0x3E << 11;
    }

    return signBitLong | (gCombinationField << 46);
}

// MARK: - Decode

/// Decodes a `D128` from its 128-bit BID encoding (IEEE 754-2019 Section 3.5.2).
///
/// Combination field decoding:
/// G[0:1] = 00,01,10        -- Case A: biased exponent E in G[0:9],
/// coefficient MSD bits in G[10:12]
/// G[0:3] = 1100,1101,1110  -- Case B: biased exponent E in G[2:11],
/// coefficient prefix = 100<G12>
/// G[0:4] = 11110           -- Infinity (lower bits discarded)
/// G[0:4] = 11111           -- NaN; G[5] selects signaling vs quiet,
/// T is the payload
///
/// Non-canonical finite coefficients (those exceeding 10^34 - 1) are treated as
/// zero per the IEEE specification. Non-canonical NaN payloads (>= 10^33) are
/// zeroed by `D128.nan`.
pub fn bid128Decode(bidHi: i64, bidLo: i64) D128 {
    const bias: i64 = 6176;
    const w5: i64 = 17;
    const t: i64 = 110;

    const sign = ushr_64_64(bidHi, 63) != 0;
    const combination = ushr_64_64(bidHi, t - 64) & 0x1FFFF;
    const coeffTHi = bidHi & ((@as(i64, 1) << (t - 64)) - 1); // lower 46 bits

    const top2 = combination >> (w5 - 2);
    const top4 = combination >> (w5 - 4);
    const top5 = combination >> (w5 - 5);

    var coeffHiPrefix: i64 = undefined;
    var qExp: i64 = undefined;

    if (top2 != 0x3) {
        qExp = (combination >> 3) - bias;
        coeffHiPrefix = combination & 0x07;
    } else if (top4 != 0xF) {
        qExp = ((combination >> 1) & ((1 << 14) - 1)) - bias;
        coeffHiPrefix = 8 + (combination & 1);
    } else if (top5 == 0x1E) {
        return d.d128_infinity(sign);
    } else {
        verify(top5 == 0x1F, "");
        const isSignaling = ((combination >> (w5 - 6)) & 1) != 0;
        var payloadCanonLo: i64 = undefined;
        var payloadCanonHi: i64 = undefined;
        if ((tier0.ucmp_int_64x64(coeffTHi, PAYLOAD_MAX_HI) > 0) or ((coeffTHi == PAYLOAD_MAX_HI) and (tier0.ucmp_int_64x64(bidLo, PAYLOAD_MAX_LO) > 0))) {
            payloadCanonLo = 0;
            payloadCanonHi = 0;
        } else {
            payloadCanonLo = bidLo;
            payloadCanonHi = coeffTHi;
        }
        return d.d128_nan_64x64(sign, isSignaling, payloadCanonLo, payloadCanonHi);
    }

    const dw1Bits = (coeffHiPrefix << @intCast(t - 64)) | coeffTHi;
    const dw0Bits = bidLo;

    if (arith.isZero_bool_128(dw0Bits, dw1Bits) or (tier0.ucmp_int_64x64(dw1Bits, COEFF_MAX_HI) > 0) or ((dw1Bits == COEFF_MAX_HI) and (tier0.ucmp_int_64x64(dw0Bits, COEFF_MAX_LO) > 0))) {
        return d.d128_zero(sign, qExp);
    }
    return d.decimalFNZ_64x64(sign, qExp, dw0Bits, dw1Bits);
}

// MARK: - D128 convenience surface

// Decode a D128 from a 128-bit BID-encoded value.
pub fn d128_from_bid128(bid: U128) D128 {
    return bid128Decode(bid.dw1(), bid.dw0());
}
/// Encode this `D128` into a 128-bit BID-encoded value.
pub fn d128_to_bid128(x: D128) U128 {
    return bid128Encode(x);
}

// MARK: - Decimal64 (BID) decode

/// Decodes a `D128` from a 64-bit BID-encoded decimal64 value (IEEE 754-2019
/// Section 3.5.2). Every decimal64 value is a strict subset of decimal128, so this decode
/// is exact and lossless -- there is no rounding, no context, and no signaling. The
/// coefficient (<= 16 digits, < 2^54) and NaN payload (<= 15 digits) each fit in a
/// single 64-bit word, so unlike `bid128Decode` this is entirely single-word.
///
/// Non-canonical finite coefficients (those exceeding 10^16 - 1) are treated as
/// zero per the IEEE specification. Non-canonical NaN payloads (>= 10^15) are
/// canonicalized to zero.
pub fn bid64Decode(bid64: i64) D128 {
    const bias: i64 = 398;
    const w5: i64 = 13;
    const t: i64 = 50;

    const sign = ushr_64_64(bid64, 63) != 0;
    const combination = ushr_64_64(bid64, t) & 0x1FFF;
    const coeffT = bid64 & ((@as(i64, 1) << t) - 1);

    const top2 = combination >> (w5 - 2);
    const top4 = combination >> (w5 - 4);
    const top5 = combination >> (w5 - 5);

    var coeffPrefix: i64 = undefined;
    var qExp: i64 = undefined;

    if (top2 != 0x3) {
        qExp = (combination >> 3) - bias;
        coeffPrefix = combination & 0x07;
    } else if (top4 != 0xF) {
        qExp = ((combination >> 1) & ((1 << 10) - 1)) - bias;
        coeffPrefix = 8 + (combination & 1);
    } else if (top5 == 0x1E) {
        return d.d128_infinity(sign);
    } else {
        verify(top5 == 0x1F, "");
        const isSignaling = ((combination >> (w5 - 6)) & 1) != 0;
        const payloadCanon: i64 = if (tier0.ucmp_int_64x64(coeffT, PAYLOAD64_MAX) > 0) 0 else coeffT;
        return d.d128_nan_64x64(sign, isSignaling, payloadCanon, 0);
    }

    const coeff = (coeffPrefix << @intCast(t)) | coeffT;

    if ((coeff == 0) or (tier0.ucmp_int_64x64(coeff, COEFF64_MAX) > 0)) {
        return d.d128_zero(sign, qExp);
    }
    return d.decimalFNZ_64x64(sign, qExp, coeff, 0);
}

// Decode a `D128` from a 64-bit BID-encoded decimal64 value, its bit pattern
// taken as one 64-bit word, mirroring the seam of `d128_from_bid128`.
pub fn d128_from_bid64(bid64: i64) D128 {
    // The word is an i64 (the analog of @bitCast from f64), mirroring the i64 dwords
    // of the U128 seam of d128_from_bid128.
    return bid64Decode(bid64);
}

// MARK: - Tests

const parse = @import("d128_parse.zig");
