// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! A residue classifies the remainder discarded by a truncating operation, relative to
//! half an ulp of the kept result (D17):
//!   RESIDUE_EXACT   (0) -- remainder == 0
//!   RESIDUE_LT_HALF (1) -- 0 < 2*remainder < divisor
//!   RESIDUE_HALF    (2) -- 2*remainder == divisor
//!   RESIDUE_GT_HALF (3) -- 2*remainder > divisor
//! Encoding: bit 1 is the round bit (>= half), bit 0 is the sticky bit -- residue =
//! (round << 1) | sticky. A residue is a plain 2-bit Int defined at the primitive layer
//! (no wrapper type). The primitive layer holds the constants and the classifiers over
//! 64- and 128-bit remainders; the Core helpers merge residues, map them through
//! subtraction, and classify 256-bit remainders and decades. Direction semantics -- what
//! a residue means under a rounding mode -- live in Round.
//!
//! In Zig: the value is carried in an i64, a bit bucket like the dwords.

const tables = @import("primitive_tables.zig");
const tier0 = @import("tier0.zig");
const arith = @import("u128_arith.zig");
const u256mod = @import("u256.zig");
const U256 = u256mod.U256;
const verify = @import("../verify.zig").verify;
const impossible = @import("../verify.zig").impossible;

pub const Residue = i64;

pub const RESIDUE_EXACT: Residue = 0;
pub const RESIDUE_LT_HALF: Residue = 1;
pub const RESIDUE_HALF: Residue = 2;
pub const RESIDUE_GT_HALF: Residue = 3;

/// Merges two residues from a single quantity (left = the higher-order
/// truncation).
pub fn residueMerge(leftResidue: Residue, rightResidue: Residue) Residue {
    verify(((leftResidue | rightResidue) & ~@as(i64, 3)) == 0, "");
    return (leftResidue | (rightResidue >> 1) | (rightResidue & 1)) & 3;
}

/// The residue of the additive inverse (subtraction) of a value.
pub fn residueSubtractionInverse(residue: Residue) Residue {
    verify((residue & ~@as(i64, 3)) == 0, "");
    // Subtraction inverse map, nybbles low-index-first: 0→0, 1→3, 2→2, 3→1.
    const INVERSE_MAP: i64 = 0x1230;
    return (INVERSE_MAP >> @intCast(residue << 2)) & 0x3;
}

/// Residue of a 256-bit remainder against a 256-bit divisor.
pub fn residueFromRemainderDivisor_256(remainder: U256, divisor: U256) Residue {
    if ((remainder.dw3() >> 63) == 0) {
        if (arith.isZero_bool_128(remainder.dw2() | remainder.dw0(), remainder.dw3() | remainder.dw1())) {
            return RESIDUE_EXACT;
        }
        const doubled = u256mod.shl1_256_256(remainder.dw0(), remainder.dw1(), remainder.dw2(), remainder.dw3());
        const c = u256mod.cmp_int_256x256(
            doubled.dw0(),
            doubled.dw1(),
            doubled.dw2(),
            doubled.dw3(),
            divisor.dw0(),
            divisor.dw1(),
            divisor.dw2(),
            divisor.dw3(),
        );
        const ge: i64 = @intFromBool(c >= 0);
        const eq: i64 = @intFromBool(c == 0);
        return (ge << 1) | (1 ^ eq);
    }
    return RESIDUE_GT_HALF;
}

/// Residue of truncating an entire decade (all digitLen digits) from a value.
pub fn residueFromDecadeWithDigitLen_128(dw0: i64, dw1: i64, digitLen: i64) Residue {
    // Cannot merge with residueFromRemainderDivisor_128: digitLen could be 39
    // but 10^39 does not fit in 128 bits.
    if ((digitLen >= 0) and (digitLen <= 38)) {
        const halfPow10 = arith.shr_128_128(tables.pow10_128_dw0(digitLen), tables.pow10_128_dw1(digitLen), 1);
        const c = arith.cmp_int_128x128(dw0, dw1, halfPow10.dw0(), halfPow10.dw1());
        const ge: i64 = @intFromBool(c >= 0);
        const eq: i64 = @intFromBool(c == 0);
        return (ge << 1) | (1 ^ eq);
    }
    verify(digitLen == 39, "");
    return RESIDUE_LT_HALF;
}

pub fn residueFromDecadeWithDigitLen_256(value: U256, digitLen: i64) Residue {
    if (arith.isZero_bool_128(value.dw2(), value.dw3())) {
        verify((digitLen >= 0) and (digitLen <= 39), "");
        return residueFromDecadeWithDigitLen_128(value.dw0(), value.dw1(), digitLen);
    }
    if ((digitLen >= 39) and (digitLen <= 77)) {
        const i = digitLen - 39;
        const halfPow10 = u256mod.shr1_256_256(
            tables.pow10_256_dw0(i),
            tables.pow10_256_dw1(i),
            tables.pow10_256_dw2(i),
            tables.pow10_256_dw3(i),
        );
        const c = u256mod.cmp_int_256x256(
            value.dw0(),
            value.dw1(),
            value.dw2(),
            value.dw3(),
            halfPow10.dw0(),
            halfPow10.dw1(),
            halfPow10.dw2(),
            halfPow10.dw3(),
        );
        const ge: i64 = @intFromBool(c >= 0);
        const eq: i64 = @intFromBool(c == 0);
        return (ge << 1) | (1 ^ eq);
    }
    impossible("invalid digitLen");
}

/// Debug spelling of a residue value.
pub fn residueName(residue: Residue) []const u8 {
    if (residue == 0) {
        return "EXACT";
    } else if (residue == 1) {
        return "LT_HALF";
    } else if (residue == 2) {
        return "HALF";
    } else if (residue == 3) {
        return "GT_HALF";
    } else {
        return "<<< INVALID RESIDUE >>>";
    }
}

// Residue of a single discarded decimal digit: 0 → EXACT, 1–4 → LT_HALF,
// 5 → HALF, 6–9 → GT_HALF, packed two bits per digit.
const DIGIT_MAP: i64 = 0b11_11_11_11_10_01_01_01_01_00;

/// Residue of a single discarded decimal digit: 0 -> EXACT, 1-4 -> LT_HALF, 5
/// -> HALF, 6-9 -> GT_HALF.
pub inline fn residueFromDecimalDigit(digit: i64) Residue {
    verify(digit < 10, "");
    return (DIGIT_MAP >> @intCast(digit << 1)) & 3;
}

/// Residue of the remainder of a truncating division. The divPow10 kernels
/// classify in place and return Quot*Residue directly (the D17 shape). The
/// _pow10 forms look up the 10^pow10 divisor; the _divisor forms take an
/// arbitrary divisor (also used by Core's general-division residue).
pub fn residueFromRemainderPow10_64(remainder: i64, pow10: i64) Residue {
    return residueFromRemainderDivisor_64(remainder, tables.pow10_128_dw0(pow10));
}

pub fn residueFromRemainderDivisor_64(remainder: i64, divisor: i64) Residue {
    if (tier0.ushr_64_64(remainder, 63) == 0) {
        if (remainder == 0) {
            return RESIDUE_EXACT;
        }
        const doubled: i64 = @bitCast(@as(u64, @bitCast(remainder)) << 1);
        const c = tier0.ucmp_int_64x64(doubled, divisor);
        const ge: i64 = @intFromBool(c >= 0);
        const eq: i64 = @intFromBool(c == 0);
        return (ge << 1) | (1 ^ eq);
    }
    return RESIDUE_GT_HALF;
}

/// Residue of a 128-bit remainder against 10^pow10.
pub fn residueFromRemainderPow10_128(remDw0: i64, remDw1: i64, pow10: i64) Residue {
    verify((pow10 >= 0) and (pow10 <= 38), "");
    return residueFromRemainderDivisor_128(remDw0, remDw1, tables.pow10_128_dw0(pow10), tables.pow10_128_dw1(pow10));
}

pub fn residueFromRemainderDivisor_128(remDw0: i64, remDw1: i64, divDw0: i64, divDw1: i64) Residue {
    if ((remDw1 >> 63) == 0) {
        if (arith.isZero_bool_128(remDw0, remDw1)) {
            return RESIDUE_EXACT;
        }
        const doubled = arith.shl_128_128(remDw0, remDw1, 1);
        const c = arith.cmp_int_128x128(doubled.dw0(), doubled.dw1(), divDw0, divDw1);
        const ge: i64 = @intFromBool(c >= 0);
        const eq: i64 = @intFromBool(c == 0);
        return (ge << 1) | (1 ^ eq);
    }
    return RESIDUE_GT_HALF;
}
