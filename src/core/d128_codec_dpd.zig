// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! DPD (Densely Packed Decimal) encode/decode for decimal128, plus a decimal64-DPD
//! decode (d128_from_dpd64). The on-the-wire format is 1 sign bit + 17-bit combination
//! field G + 110-bit trailing significand T encoded as 11 declets of 10 bits. The
//! declet codec is Cowlishaw's branchless dpd2bcd/bcd2dpd.
//!
//! In Zig: left-shift packing goes through the u64 bit pattern.

const dpw = @import("../primitive/div_pow10_word_reciprocal.zig"); // udiv128_pow10, udiv128by64_pow10
const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const tier0 = @import("../primitive/tier0.zig");
const arith = @import("../primitive/u128_arith.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const tables = @import("../primitive/primitive_tables.zig");
const Quot128Rem64 = @import("../primitive/quot128_rem64.zig").Quot128Rem64;
const divRem_q128r64_128x64 = @import("../primitive/u128_divrem.zig").divRem_q128r64_128x64;
const U128 = @import("../primitive/u128.zig").U128;
const verify = @import("../verify.zig").verify;

const ushr_64_64 = tier0.ushr_64_64;

const EIGHTEEN_NINES: i64 = 999999999999999999; // 10^18 - 1
const TEN_POW_15_U64: i64 = 1000000000000000;
const TEN_POW_18_U64: i64 = 1000000000000000000;

// MARK: - Declet codec (Cowlishaw's tables, branchless)

/// Decodes a 128-bit decimal value from DPD (Densely Packed Decimal) format.
///
/// The 128-bit value is split into two 64-bit words, with `dpdHi` holding the
/// most significant bits (including the sign, combination field, and upper
/// significand) and `dpdLo` holding the lower 64 bits of the significand.
///
/// The combination field is decoded as follows:
/// - G0-G1 != 11: Case A, leading significand digit 0-7
/// - G0-G3 != 1111: Case B, leading significand digit 8-9
/// - G0-G4 == 11110: Infinity
/// - G0-G4 == 11111: NaN (G5 indicates signaling)
///
/// The trailing significand bits are decoded from 11 DPD declets into a
/// binary integer, which is then combined with the leading digit to form
/// the full coefficient.
pub fn dpd128Decode(dpdHi: i64, dpdLo: i64) D128 {
    const bias: i64 = 6176;
    const w: i64 = 12;
    const w5: i64 = 17;
    const t: i64 = 110;

    const sign = ushr_64_64(dpdHi, 63) != 0;
    const combination = ushr_64_64(dpdHi, t - 64) & 0x1FFFF;
    const expContinuation = combination & 0x0FFF;

    var d0: i64 = undefined;
    var qExp: i64 = undefined;
    var isNaN = false;

    const top2 = combination >> (w5 - 2);
    const top4 = combination >> (w5 - 4);
    const top5 = combination >> (w5 - 5);

    if (top2 != 0x3) {
        qExp = ((top2 << w) | expContinuation) - bias;
        d0 = (combination >> w) & 0x7;
    } else if (top4 != 0xF) {
        qExp = ((((combination >> (w5 - 4)) & 0x3) << w) | expContinuation) - bias;
        d0 = 8 + ((combination >> w) & 0x1);
    } else if (top5 == 0x1E) {
        return d.d128_infinity(sign);
    } else {
        verify(top5 == 0x1F, "");
        isNaN = true;
        d0 = 0;
        qExp = 0;
    }

    const decletsHi6 = (d0 << 50) | ((dpdHi & 0x3FFFFFFFFFFF) << 4) | ushr_64_64(dpdLo, 60);
    const decletsLo6 = dpdLo & 0x0FFFFFFFFFFFFFFF; // 60 bits

    const binHi = binFromDecletsUpTo7(decletsHi6);
    const binLo = binFromDecletsUpTo7(decletsLo6);

    var coeffLo: i64 = undefined;
    var coeffHi: i64 = undefined;
    if (binHi == 0) {
        coeffLo = binLo;
        coeffHi = 0;
    } else {
        const prodHi = arith.mul_128_64x64(binHi, TEN_POW_18_U64);
        const sum = arith.add_128_128x128(prodHi.dw0(), prodHi.dw1(), binLo, 0);
        coeffLo = sum.dw0();
        coeffHi = sum.dw1();
    }

    if (isNaN) {
        const isSignaling = ((combination >> (w5 - 6)) & 1) != 0;
        return d.d128_nan_64x64(sign, isSignaling, coeffLo, coeffHi);
    }
    if (arith.isZero_bool_128(coeffLo, coeffHi)) {
        return d.d128_zero(sign, qExp);
    }
    return d.decimalFNZ_64x64(sign, qExp, coeffLo, coeffHi);
}

/// Encodes a `D128` value into DPD (Densely Packed Decimal) 128-bit format.
///
/// The coefficient is split into three parts:
/// - The most significant digit (0..9), encoded directly into the combination field
/// - The next 15 digits, encoded as 5 DPD declets into the high significand bits
/// - The least significant 18 digits, encoded as 6 DPD declets into the low significand bits
///
/// Returned as a `U128`:
/// - High 64 bits: sign bit, 17-bit combination field G, and upper 46 bits of T
/// - Low 64 bits: lower 64 bits of T
pub fn dpd128Encode(dd: D128) U128 {
    var coeff: U128 = undefined;
    if (d.d128_isFinite(dd)) {
        coeff = d.d128_u128(dd);
    } else if (d.d128_isNaN(dd)) {
        coeff = d.d128_nanPayload(dd);
    } else {
        verify(d.d128_isInfinite(dd), "");
        coeff = U128{ .v = 0 };
    }
    verify(tables.isLt_pow10_34_bool_128(coeff.dw0(), coeff.dw1()), "");

    const dlen = calc.digitLen_int_128(coeff.dw0(), coeff.dw1());
    verify(dlen <= 34, "");

    var mostSigBcd4: i64 = 0;
    var declets5Hi: i64 = 0;
    var binLo: i64 = undefined;

    if (dlen > 18) {
        // The coefficient is below 10^34, so its high word is below 10^18 and the quotient
        // fits one word.
        const qr = dpw.udiv128_pow10(@bitCast(coeff.dw1()), @bitCast(coeff.dw0()), 18);
        binLo = @bitCast(qr.r);
        var binHi: i64 = @bitCast(qr.q);
        if (tier0.ucmp_int_64x64(binHi, TEN_POW_15_U64) >= 0) {
            const tq = tier0.udiv_64_64x64(binHi, TEN_POW_15_U64);
            binHi = binHi - (tq * TEN_POW_15_U64);
            mostSigBcd4 = tq;
            verify((mostSigBcd4 >= 0) and (mostSigBcd4 <= 9), "");
        }
        verify(tier0.ucmp_int_64x64(binHi, TEN_POW_15_U64) < 0, "");
        declets5Hi = declets6FromBin(binHi);
    } else {
        verify(coeff.dw1() == 0, "");
        binLo = coeff.dw0();
    }

    const declets6Lo = declets6FromBin(binLo);
    const signCombo = encodeSignAndGCombinationFieldDpd128(dd, mostSigBcd4);
    const dpdLo = (declets5Hi << 60) | declets6Lo;
    const dpdHi = (signCombo << 46) | ushr_64_64(declets5Hi, 4);
    return arith.fromLoHi_128_64x64(dpdLo, dpdHi);
}

/// Encodes the sign bit and 17-bit G (combination) field for a DPD-128 value.
///
/// The combination field encodes the sign, exponent MSBs, and most significant
/// digit according to the IEEE 754-2019 DPD rules:
/// - Case A (digit 0-7): `0ee ddd` or `10e eee` -- exponent MSBs in G0-G1, digit in G2-G4
/// - Case B (digit 8-9): `110e ed` or `111e ed` -- exponent MSBs in G2-G3, digit low bit in G4
/// - Infinity: G0-G4 = `11110`
/// - NaN: G0-G4 = `11111`, G5 = signaling flag
///
/// Returns an 18-bit value: bit 17 is the sign, bits 16-0 are the G field.
fn encodeSignAndGCombinationFieldDpd128(dd: D128, mostSigBcd4: i64) i64 {
    const sBit = d.d128_signBit(dd);
    var gField: i64 = undefined;

    if (d.d128_isFinite(dd)) {
        verify((mostSigBcd4 >= 0) and (mostSigBcd4 <= 9), "");
        const biasedQExp = d.d128_qExp(dd) + 6176;
        const expMSB = (biasedQExp >> 12) & 0x3;
        const expLSB = biasedQExp & 0x0FFF;

        var gPrefix: i64 = undefined;
        if (mostSigBcd4 <= 7) {
            gPrefix = (expMSB << 3) | (mostSigBcd4 & 0x7); // Case A
        } else {
            gPrefix = 0x18 | (expMSB << 1) | (mostSigBcd4 & 0x1); // Case B
        }
        gField = (gPrefix << 12) | expLSB;
    } else if (d.d128_isInfinite(dd)) {
        gField = 0x1E << 12;
    } else {
        verify(d.d128_isNaN(dd), "");
        const isSignaling: i64 = if (d.d128_isSignaling(dd)) 1 else 0;
        gField = (0x1F << 12) | (isSignaling << 11);
    }
    return (sBit << 17) | gField;
}

/// Decodes up to 7 DPD declets packed into an `i64` into a binary integer.
///
/// Declets are packed 10 bits each from least significant to most significant.
/// The topmost declet may use fewer than 10 bits (at most 4), corresponding to
/// the leading digit of a 34-digit decimal128 coefficient (0-9).
fn binFromDecletsUpTo7(declets7: i64) i64 {
    var bin: i64 = 0;
    var decletsT = declets7;
    var multiplier: i64 = 1;
    while (decletsT != 0) {
        const declet = decletsT & 0x3FF;
        const bin1 = dpdDecodeDeclet(declet);
        bin = bin + (bin1 * multiplier);
        multiplier = multiplier * 1000;
        decletsT = ushr_64_64(decletsT, 10);
    }
    return bin;
}

/// Encodes a binary integer into 6 DPD declets.
///
/// Repeatedly extracts the least significant 3 decimal digits via a
/// magic-constant reciprocal multiply, encodes each as a 10-bit DPD declet,
/// and packs them from least significant to most significant.
///
/// - parameter bin: 0..999_999_999_999_999_999 (at most 18 decimal digits).
/// - returns: 60-bit value: 6 packed DPD declets, 10 bits each, LSB-first.
fn declets6FromBin(bin: i64) i64 {
    verify(tier0.ucmp_int_64x64(bin, EIGHTEEN_NINES) <= 0, "");
    var t = bin;
    var declets6: i64 = 0;
    var shift: i64 = 0;
    while (t != 0) {
        const q = ushr_64_64(tier0.umulHi_64_64x64(t, 0x020C49BA5E353F7D), 3); // t / 1000
        const r = t - (q * 1000);
        const declet = dpdEncodeDeclet(r);
        declets6 |= (declet << @intCast(shift));
        shift += 10;
        t = q;
    }
    return declets6;
}

/// Decode a 10-bit IEEE-754 DPD declet (bits 9..0) into 0..999.
/// Mapping: bit9..bit0 -> p q r s t u v w x y
/// Equations: Cowlishaw's dpd2bcd (handles canonical and non-canonical forms).
pub fn dpdDecodeDeclet(declet: i64) i64 {
    verify(tier0.ucmp_int_64x64(declet, 1023) <= 0, "");
    if (declet == 0) {
        return 0;
    }

    const p = ushr_64_64(declet, 9) & 1;
    const q = ushr_64_64(declet, 8) & 1;
    const r = ushr_64_64(declet, 7) & 1;
    const s = ushr_64_64(declet, 6) & 1;
    const t = ushr_64_64(declet, 5) & 1;
    const u = ushr_64_64(declet, 4) & 1;
    const v = ushr_64_64(declet, 3) & 1;
    const w = ushr_64_64(declet, 2) & 1;
    const x = ushr_64_64(declet, 1) & 1;
    const y = declet & 1;

    const ns = s ^ 1;
    const nx = x ^ 1;
    const nv = v ^ 1;
    const nw = w ^ 1;
    const nt = t ^ 1;

    const a = (v & w) & (ns | t | nx);
    const b = p & (nv | nw | (s & (t ^ 1) & x));
    const c = q & (nv | nw | (s & (t ^ 1) & x));
    const dd = r;

    const e = v & ((nw & x) | ((t ^ 1) & x) | (s & x));
    const f = (s & (nv | nx)) | (p & ns & t & v & w & x);
    const g = (t & (nv | nx)) | (q & ns & t & w);
    const h = u;

    const i = v & ((nw & nx) | (w & x & (s | t)));
    const j = (nv & w) | (s & v & nw & x) | (p & w & (nx | (ns & (t ^ 1))));
    const k = (nv & x) | (t & nw & x) | (q & v & w & (nx | (ns & nt)));
    const m = y;

    const d2 = (a << 3) | (b << 2) | (c << 1) | dd;
    const d1 = (e << 3) | (f << 2) | (g << 1) | h;
    const d0 = (i << 3) | (j << 2) | (k << 1) | m;

    return d2 * 100 + d1 * 10 + d0;
}

/// Encode 0..999 into a 10-bit IEEE-754 DPD declet.
pub fn dpdEncodeDeclet(n: i64) i64 {
    verify(tier0.ucmp_int_64x64(n, 999) <= 0, "");
    if (n == 0) {
        return 0;
    }

    const q10 = ushr_64_64(n * 205, 11); // n / 10
    const q100 = ushr_64_64(n * 41, 12); // n / 100

    const d2 = q100;
    const d1 = q10 - (q100 * 10);
    const d0 = n - (q10 * 10);

    const a = ushr_64_64(d2, 3) & 1;
    const b = ushr_64_64(d2, 2) & 1;
    const c = ushr_64_64(d2, 1) & 1;
    const dd = d2 & 1;

    const e = ushr_64_64(d1, 3) & 1;
    const f = ushr_64_64(d1, 2) & 1;
    const g = ushr_64_64(d1, 1) & 1;
    const h = d1 & 1;

    const i = ushr_64_64(d0, 3) & 1;
    const j = ushr_64_64(d0, 2) & 1;
    const k = ushr_64_64(d0, 1) & 1;
    const m = d0 & 1;

    const na = a ^ 1;
    const ne = e ^ 1;
    const ni = i ^ 1;

    const p = b | ((a & j) | ((a & f) & i));
    const q = c | ((a & k) | ((a & g) & i));
    const r = dd;
    const s = (f & (na | ni)) | ((na & (e & j)) | (e & i));
    const t = g | ((na & (e & k)) | (a & i));
    const u = h;
    const v = a | (e | i);
    const w = a | ((e & i) | (ne & j));
    const x = e | ((a & i) | (na & k));
    const y = m;

    return (p << 9) | (q << 8) | (r << 7) | (s << 6) | (t << 5) | (u << 4) | (v << 3) | (w << 2) | (x << 1) | y;
}

// MARK: - D128 convenience surface

// Decode a D128 from a 128-bit DPD-encoded value.
pub fn d128_from_dpd128(dpd: U128) D128 {
    return dpd128Decode(dpd.dw1(), dpd.dw0());
}
/// Encode this `D128` into a 128-bit DPD-encoded value.
pub fn d128_to_dpd128(x: D128) U128 {
    return dpd128Encode(x);
}

// MARK: - Decimal64 (DPD) decode

/// Decodes a `D128` from a 64-bit DPD-encoded decimal64 value (IEEE 754-2019
/// Section 3.5.2). Every decimal64 value is a strict subset of decimal128, so this decode
/// is exact and lossless -- there is no rounding, no context, and no signaling. The
/// 16-digit coefficient (< 2^54) and 15-digit NaN payload each fit in a single
/// 64-bit word, so unlike `dpd128Decode` this is entirely single-word.
///
/// The 50-bit trailing significand T holds 5 DPD declets (the low 15 digits); the
/// most significant digit d0 (0..9) comes from the combination field G. Declet
/// decoding is shared with `dpd128Decode` via `binFromDecletsUpTo7` /
/// `dpdDecodeDeclet`.
///
/// The combination field decodes exactly as for decimal128, only narrower:
/// - G0-G1 != 11: Case A, leading significand digit 0-7
/// - G0-G3 != 1111: Case B, leading significand digit 8-9
/// - G0-G4 == 11110: Infinity
/// - G0-G4 == 11111: NaN (G5 indicates signaling)
///
/// Non-canonical finite coefficients and NaN payloads cannot arise from DPD (every
/// declet decodes to 0..999), so d0 + 5 declets tops out at exactly 10^16 - 1;
/// canonicalization is handled by the D128 factories.
pub fn dpd64Decode(dpd64: i64) D128 {
    const bias: i64 = 398;
    const w: i64 = 8;
    const w5: i64 = 13;
    const t: i64 = 50;

    const sign = ushr_64_64(dpd64, 63) != 0;
    const combination = ushr_64_64(dpd64, t) & 0x1FFF;
    const coeffT = dpd64 & ((@as(i64, 1) << t) - 1);
    const expContinuation = combination & 0xFF;

    var d0: i64 = undefined;
    var qExp: i64 = undefined;
    var isNaN = false;

    const top2 = combination >> (w5 - 2);
    const top4 = combination >> (w5 - 4);
    const top5 = combination >> (w5 - 5);

    if (top2 != 0x3) {
        qExp = ((top2 << w) | expContinuation) - bias;
        d0 = (combination >> w) & 0x7;
    } else if (top4 != 0xF) {
        qExp = ((((combination >> (w5 - 4)) & 0x3) << w) | expContinuation) - bias;
        d0 = 8 + ((combination >> w) & 0x1);
    } else if (top5 == 0x1E) {
        return d.d128_infinity(sign);
    } else {
        verify(top5 == 0x1F, "");
        isNaN = true;
        d0 = 0;
        qExp = 0;
    }

    const coeff = binFromDecletsUpTo7((d0 << 50) | coeffT);

    if (isNaN) {
        const isSignaling = ((combination >> (w5 - 6)) & 1) != 0;
        return d.d128_nan_64x64(sign, isSignaling, coeff, 0);
    }
    if (coeff == 0) {
        return d.d128_zero(sign, qExp);
    }
    return d.decimalFNZ_64x64(sign, qExp, coeff, 0);
}

// Decode a `D128` from a 64-bit DPD-encoded decimal64 value, its bit pattern
// taken as one 64-bit word, mirroring the seam of `d128_from_bid64`.
pub fn d128_from_dpd64(dpd64: i64) D128 {
    // The word is an i64 (the analog of @bitCast from f64), mirroring the seam of
    // d128_from_bid64.
    return dpd64Decode(dpd64);
}

// MARK: - Tests

const parse = @import("d128_parse.zig");
const bidmod = @import("d128_codec_bid.zig");
