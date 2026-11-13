//! The length family (PrimitiveLayer.md D6, D22): bitLen/digitLen over 128- and
//! 256-bit magnitudes. digitLen is the two-step (bitLen*1233)>>12 floor estimate
//! plus one unsigned POW10 compare; bitLen composes from leading-zero counts
//! (here, native `u128`/`u256` clz — D-Z2). Lengths are recomputed, never cached
//! (D7).

const std = @import("std");
const tables = @import("primitive_tables.zig");
const u256mod = @import("u256.zig");
const verify = @import("../verify.zig").verify;

inline fn p128(dw0: i64, dw1: i64) u128 {
    return (@as(u128, @as(u64, @bitCast(dw1))) << 64) | @as(u128, @as(u64, @bitCast(dw0)));
}

// Bit length of a non-negative int; calcBitLenInt(0) == 0.
inline fn calcBitLenInt(x: i64) i64 {
    verify(x >= 0, "");
    return 32 - @as(i64, @clz(@as(u32, @intCast(x))));
}

/// Decimal digit length of a small non-negative scalar (qExp etc.). Used by
/// D128Print.
pub fn digitLen_int_32(x: i64) i64 {
    verify(x >= 0, "");
    return calcDigitLen64(calcBitLenInt(x), @as(u32, @intCast(x)));
}

// Digit length of a 64-bit value given its bit length.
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

const expectEqual = std.testing.expectEqual;

test "bitLen 128/256" {
    try expectEqual(@as(i64, 0), bitLen_int_128(0, 0));
    try expectEqual(@as(i64, 1), bitLen_int_128(1, 0));
    try expectEqual(@as(i64, 65), bitLen_int_128(0, 1));
    try expectEqual(@as(i64, 130), bitLen_int_256(tables.pow10_256_dw0(0), tables.pow10_256_dw1(0), tables.pow10_256_dw2(0), tables.pow10_256_dw3(0))); // 10^39
}

test "digitLen 128 across the decade boundary" {
    try expectEqual(@as(i64, 1), digitLen_int_128(9, 0));
    try expectEqual(@as(i64, 2), digitLen_int_128(10, 0));
    try expectEqual(@as(i64, 39), digitLen_int_128(tables.pow10_128_dw0(38), tables.pow10_128_dw1(38))); // 10^38 has 39 digits
}

test "digitLen 256 and 32" {
    // 10^39 has 40 digits.
    try expectEqual(@as(i64, 40), digitLen_int_256(tables.pow10_256_dw0(0), tables.pow10_256_dw1(0), tables.pow10_256_dw2(0), tables.pow10_256_dw3(0)));
    try expectEqual(@as(i64, 0), digitLen_int_32(0)); // digitLen(0) == 0
    try expectEqual(@as(i64, 3), digitLen_int_32(100));
    try expectEqual(@as(i64, 10), digitLen_int_32(2000000000));
}
