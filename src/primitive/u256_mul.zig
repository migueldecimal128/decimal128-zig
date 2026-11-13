//! The U256 mul family (PrimitiveLayer.md §4.2). Native `u256` (D-Z2/D-Z9):
//! widening 128×128→256 is a plain native product; the wider forms use
//! `@mulWithOverflow` and trap where the result must fit. The C carry-column
//! synthesis collapses to native ops here.

const std = @import("std");
const U256 = @import("u256.zig").U256;
const impossible = @import("../verify.zig").impossible;

inline fn p128(dw0: i64, dw1: i64) u256 {
    return @as(u256, (@as(u128, @as(u64, @bitCast(dw1))) << 64) | @as(u128, @as(u64, @bitCast(dw0))));
}
inline fn p256(d0: i64, d1: i64, d2: i64, d3: i64) u256 {
    return U256.new(d0, d1, d2, d3).v;
}
inline fn u64x(y: i64) u256 {
    return @as(u256, @as(u64, @bitCast(y)));
}

/// Interior helper (§3.4, D25): 128×64 → 192, fits by construction. Consumed
/// only by mulPow10_256_256.
pub fn mul_256_128x64(xDw0: i64, xDw1: i64, y: i64) U256 {
    return U256{ .v = p128(xDw0, xDw1) *% u64x(y) };
}

/// Full-width 128×128 → 256 (fits by construction).
pub fn mul_256_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) U256 {
    return U256{ .v = p128(xDw0, xDw1) *% p128(yDw0, yDw1) };
}

pub fn mul_256_256x64(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, y: i64) U256 {
    const r = @mulWithOverflow(p256(xDw0, xDw1, xDw2, xDw3), u64x(y));
    if (r[1] != 0) {
        impossible("mul_256_256x64 overflow");
    }
    return U256{ .v = r[0] };
}

pub fn mul_256_256x128(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, yDw0: i64, yDw1: i64) U256 {
    const r = @mulWithOverflow(p256(xDw0, xDw1, xDw2, xDw3), p128(yDw0, yDw1));
    if (r[1] != 0) {
        impossible("mul_256_256x128 overflow");
    }
    return U256{ .v = r[0] };
}

pub fn mul_256_256x256(
    xDw0: i64,
    xDw1: i64,
    xDw2: i64,
    xDw3: i64,
    yDw0: i64,
    yDw1: i64,
    yDw2: i64,
    yDw3: i64,
) U256 {
    const r = @mulWithOverflow(p256(xDw0, xDw1, xDw2, xDw3), p256(yDw0, yDw1, yDw2, yDw3));
    if (r[1] != 0) {
        impossible("mul_256_256x256 overflow");
    }
    return U256{ .v = r[0] };
}

const expectEqual = std.testing.expectEqual;

test "128x128 widening product" {
    const r = mul_256_128x128(-1, -1, -1, -1); // (2^128-1)^2
    const expect = (@as(u256, (@as(u128, 0) -% 1)) *% @as(u256, (@as(u128, 0) -% 1)));
    try expectEqual(expect, r.v);
}

test "256x64 and 128x64" {
    const r = mul_256_256x64(3, 0, 0, 0, 7);
    try expectEqual(U256.new(21, 0, 0, 0).v, r.v);
    const s = mul_256_128x64(-1, 0, 2); // (2^64-1)*2
    try expectEqual(@as(u256, (@as(u256, 1) << 65) - 2), s.v);
}
