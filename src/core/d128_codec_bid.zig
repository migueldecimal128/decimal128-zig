//! BID (Binary Integer Decimal) interchange codec for decimal128, plus a
//! decimal64-BID decode. Left-shift packing goes through the u64 bit pattern
//! (the sign bit lands at bit 63).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const tier0 = @import("../primitive/tier0.zig");
const arith = @import("../primitive/u128_arith.zig");
const U128 = @import("../primitive/u128.zig").U128;
const verify = @import("../verify.zig").verify;

const ushr_64_64 = tier0.ushr_64_64;
const ucmp = tier0.ucmp_int_64x64;

inline fn shl(v: i64, n: i64) i64 {
    return @bitCast(@as(u64, @bitCast(v)) << @intCast(n));
}

const QTINY_NEG_6176: i64 = -6176;
const QMAX_6111: i64 = 6111;

const COEFF_MAX_HI: i64 = 0x0001ED09BEAD87C0; // 10^34 - 1, hi
const COEFF_MAX_LO: i64 = 0x378D8E63FFFFFFFF; // 10^34 - 1, lo
const PAYLOAD_MAX_HI: i64 = 0x0000314DC6448D93; // 10^33 - 1, hi
const PAYLOAD_MAX_LO: i64 = 0x38C15B09FFFFFFFF; // 10^33 - 1, lo
const COEFF64_MAX: i64 = 9999999999999999; // 10^16 - 1
const PAYLOAD64_MAX: i64 = 999999999999999; // 10^15 - 1

// MARK: - Encode

pub fn bid128Encode(dd: D128) U128 {
    var coeff: U128 = undefined;
    if (d.d128_isFIN(dd)) {
        coeff = d.d128_u128(dd);
    } else if (d.d128_isNAN(dd)) {
        coeff = d.d128_nanPayload(dd);
    } else {
        verify(d.d128_isINF(dd), "");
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

fn encodeSignAndGCombinationFieldBid128(dd: D128, mostSigBits3: i64) i64 {
    const signBitLong = shl(d.d128_signBit(dd), 63);
    var gCombinationField: i64 = undefined;

    if (d.d128_isFIN(dd)) {
        const qExp = d.d128_qExp(dd);
        verify((qExp >= QTINY_NEG_6176) and (qExp <= QMAX_6111), "");
        const biasedQExp = qExp - QTINY_NEG_6176; // bias 6176
        verify((biasedQExp & 0x3000) != 0x3000, "");
        gCombinationField = shl(biasedQExp, 3) | mostSigBits3;
    } else if (d.d128_isINF(dd)) {
        gCombinationField = 0x1E << 12; // G[0:4] = 11110
    } else {
        verify(d.d128_isNAN(dd), "");
        gCombinationField = if (d.d128_isSNAN(dd)) 0x3F << 11 else 0x3E << 11;
    }

    return signBitLong | shl(gCombinationField, 46);
}

// MARK: - Decode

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
        if ((ucmp(coeffTHi, PAYLOAD_MAX_HI) > 0) or ((coeffTHi == PAYLOAD_MAX_HI) and (ucmp(bidLo, PAYLOAD_MAX_LO) > 0))) {
            payloadCanonLo = 0;
            payloadCanonHi = 0;
        } else {
            payloadCanonLo = bidLo;
            payloadCanonHi = coeffTHi;
        }
        return d.d128_nan_64x64(sign, isSignaling, payloadCanonLo, payloadCanonHi);
    }

    const dw1Bits = shl(coeffHiPrefix, t - 64) | coeffTHi;
    const dw0Bits = bidLo;

    if (arith.isZero_bool_128(dw0Bits, dw1Bits) or (ucmp(dw1Bits, COEFF_MAX_HI) > 0) or ((dw1Bits == COEFF_MAX_HI) and (ucmp(dw0Bits, COEFF_MAX_LO) > 0))) {
        return d.d128_zero(sign, qExp);
    }
    return d.decimalFNZ_64x64(sign, qExp, dw0Bits, dw1Bits);
}

// MARK: - D128 convenience surface

// Decode a D128 from a 128-bit BID-encoded value.
pub fn d128_from_bid128(bid: U128) D128 {
    return bid128Decode(bid.dw1(), bid.dw0());
}
pub fn d128_to_bid128(x: D128) U128 {
    return bid128Encode(x);
}

// MARK: - Decimal64 (BID) decode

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
        const payloadCanon: i64 = if (ucmp(coeffT, PAYLOAD64_MAX) > 0) 0 else coeffT;
        return d.d128_nan_64x64(sign, isSignaling, payloadCanon, 0);
    }

    const coeff = shl(coeffPrefix, t) | coeffT;

    if ((coeff == 0) or (ucmp(coeff, COEFF64_MAX) > 0)) {
        return d.d128_zero(sign, qExp);
    }
    return d.decimalFNZ_64x64(sign, qExp, coeff, 0);
}

// Decode a D128 from a 64-bit BID-encoded decimal64 value. The bit pattern is taken
// as an i64 (the analog of @bitCast from f64), mirroring the i64 dwords of the U128
// seam of d128_from_bid128.
pub fn d128_from_bid64(bid64: i64) D128 {
    return bid64Decode(bid64);
}

// MARK: - Tests

const parse = @import("d128_parse.zig");
const expect = std.testing.expect;

test "bid128 encode/decode round-trips through the value" {
    const cases = [_][]const u8{ "0", "123", "-45.6", "1.5E+100", "9.999999999999999999999999999999999E+6144", "Infinity", "-Infinity", "NaN", "sNaN" };
    for (cases) |c| {
        const x = parse.d128_parseOrNaN(c);
        const bid = d128_to_bid128(x);
        const y = d128_from_bid128(bid);
        try expect(d.d128_bitwiseEQ(x, y) or (d.d128_isNAN(x) and d.d128_isNAN(y)));
    }
}

test "bid64 decode of the all-zero word is +0 at qExp -398" {
    const zero = d128_from_bid64(0);
    try expect(d.d128_isZER(zero) and !d.d128_isNegative(zero) and d.d128_qExp(zero) == -398);
    // decimal64 coefficient 1, exponent 0: biasedExp 398 = 0x18E, prefix 0 →
    // combination = 0x18E<<3 = 0xC70, placed above the 50-bit trailing field.
    const one64: i64 = @bitCast((@as(u64, 0xC70) << 50) | 1);
    const dv = d128_from_bid64(one64);
    try expect(d.d128_qExp(dv) == 0 and d.d128_u128(dv).v == 1 and !d.d128_isNegative(dv));
}
