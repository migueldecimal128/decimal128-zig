// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The length family (PrimitiveLayer.md D6, D22): bitLen/digitLen over 128- and 256-bit
//! magnitudes. Limb forms only (D23/D24): operands are ascending dword limbs; trailing
//! scalars (the precomputed bitLen) last. digitLen is the two-step (bitLen * 1233) >> 12
//! floor estimate plus one unsigned POW10 compare; bitLen composes from leading-zero
//! counts. Lengths are always recomputed, never cached (D7). digitLen_int_32 is the
//! scalar (32-bit-operand) member of the contract length family (D32, narrowing D22);
//! helpers such as calcBitLenInt and calcDigitLen64 are platform-local decomposition per
//! D6, not contract.
//!
//! In Zig: bitLen uses the native u128/u256 clz (D-Z2).

const tables = @import("primitive_tables.zig");
const u256mod = @import("u256.zig");
const verify = @import("../verify.zig").verify;

inline fn p128(dw0: i64, dw1: i64) u128 {
    return (@as(u128, @as(u64, @bitCast(dw1))) << 64) | @as(u128, @as(u64, @bitCast(dw0)));
}

// Bit length of a non-negative Int; calcBitLenInt(0) == 0.
inline fn calcBitLenInt(x: i64) i64 {
    verify(x >= 0, "");
    return 32 - @as(i64, @clz(@as(u32, @intCast(x))));
}

/// Decimal digit length of a small non-negative scalar (qExp etc.): the same
/// (bitLen * 1233) >> 12 estimate plus one POW10 compare as the 128-bit form.
pub fn digitLen_int_32(x: i64) i64 {
    verify(x >= 0, "");
    return calcDigitLen64(calcBitLenInt(x), @as(u32, @intCast(x)));
}

// Digit length of a 64-bit value given its bit length: the (bitLen * 1233) >>
// 12 estimate plus one unsigned POW10 compare.
inline fn calcDigitLen64(bitLen: i64, x: u64) i64 {
    const loDigitCount = (bitLen * 1233) >> 12;
    const hiDigitCount = loDigitCount + 1;
    if (x < @as(u64, @bitCast(tables.pow10_128_dw0(loDigitCount)))) {
        return loDigitCount;
    }
    return hiDigitCount;
}

pub fn bitLen_int_128(xDw0: i64, xDw1: i64) i64 {
    return 128 - @as(i64, @clz(p128(xDw0, xDw1)));
}

pub fn digitLen_int_128(xDw0: i64, xDw1: i64) i64 {
    return digitLen_int_128_withBitLen(xDw0, xDw1, bitLen_int_128(xDw0, xDw1));
}

pub fn digitLen_int_128_withBitLen(xDw0: i64, xDw1: i64, bitLen: i64) i64 {
    const loDigitCount = (bitLen * 1233) >> 12;
    const hiDigitCount = loDigitCount + 1;
    if (tables.cmp_int_128x128_pow10(xDw0, xDw1, loDigitCount) < 0) {
        return loDigitCount;
    }
    return hiDigitCount;
}

pub fn bitLen_int_256(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64) i64 {
    return u256mod.U256.new(xDw0, xDw1, xDw2, xDw3).bitLen();
}

pub fn digitLen_int_256(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64) i64 {
    if ((xDw2 | xDw3) != 0) {
        return digitLen_int_256_withBitLen(xDw0, xDw1, xDw2, xDw3, bitLen_int_256(xDw0, xDw1, xDw2, xDw3));
    }
    return digitLen_int_128_withBitLen(xDw0, xDw1, bitLen_int_128(xDw0, xDw1));
}

pub fn digitLen_int_256_withBitLen(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, bitLen: i64) i64 {
    if (bitLen <= 128) {
        return digitLen_int_128_withBitLen(xDw0, xDw1, bitLen);
    }
    // bitLen > 128: needs the U256 region lookup. 10^39 (quad index 0) has bitLen 130.
    var loDigitCount = (bitLen * 1233) >> 12;
    if (loDigitCount < 39) {
        loDigitCount = 39;
    }
    const b = loDigitCount - 39; // 0-based quad index
    const less = u256mod.cmp_int_256x256(
        xDw0,
        xDw1,
        xDw2,
        xDw3,
        tables.pow10_256_dw0(b),
        tables.pow10_256_dw1(b),
        tables.pow10_256_dw2(b),
        tables.pow10_256_dw3(b),
    ) < 0;
    return if (less) loDigitCount else loDigitCount + 1;
}
