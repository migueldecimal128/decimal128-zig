// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The U128 core vocabulary (PrimitiveLayer.md Section 5, D5): the uniformly named
//! operations through which core code expresses all 128-bit arithmetic. The limb forms
//! (xDw0, xDw1, ... -- operand-major, ascending per D23) are the uniform-API
//! implementations. Arithmetic is wrapping (bit-bucket semantics), matching the native
//! &+ / &- / &* expressions these calls replace in core.
//!
//! In Zig: the bodies reconstruct the native u128 (free in registers, D-Z2) and use the
//! +% / -% / *% family.

const std = @import("std");
const U128 = @import("u128.zig").U128;
const verify = @import("../verify.zig").verify;
const addsub256 = @import("u256_addsub.zig");

inline fn packv(dw0: i64, dw1: i64) u128 {
    return (@as(u128, @as(u64, @bitCast(dw1))) << 64) | @as(u128, @as(u64, @bitCast(dw0)));
}

pub inline fn add_128_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) U128 {
    return U128{ .v = packv(xDw0, xDw1) +% packv(yDw0, yDw1) };
}

pub inline fn sub_128_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) U128 {
    return U128{ .v = packv(xDw0, xDw1) -% packv(yDw0, yDw1) };
}

pub inline fn mul_128_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) U128 {
    return U128{ .v = packv(xDw0, xDw1) *% packv(yDw0, yDw1) };
}

pub inline fn shl_128_128(xDw0: i64, xDw1: i64, n: i64) U128 {
    verify((n >= 0) and (n < 128), "");
    return U128{ .v = packv(xDw0, xDw1) << @as(u7, @intCast(n)) };
}

pub inline fn shr_128_128(xDw0: i64, xDw1: i64, n: i64) U128 {
    verify((n >= 0) and (n < 128), "");
    return U128{ .v = packv(xDw0, xDw1) >> @as(u7, @intCast(n)) };
}

pub inline fn and_128_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) U128 {
    return U128{ .v = packv(xDw0, xDw1) & packv(yDw0, yDw1) };
}

pub inline fn or_128_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) U128 {
    return U128{ .v = packv(xDw0, xDw1) | packv(yDw0, yDw1) };
}

pub inline fn not_128_128(xDw0: i64, xDw1: i64) U128 {
    return U128{ .v = ~packv(xDw0, xDw1) };
}

/// -1/0/+1 unsigned 128-bit compare: high limb first, the low limb to break a
/// tie.
pub inline fn cmp_int_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) i64 {
    const x = packv(xDw0, xDw1);
    const y = packv(yDw0, yDw1);
    return if (x < y) -1 else if (x == y) 0 else 1;
}

pub inline fn isZero_bool_128(xDw0: i64, xDw1: i64) bool {
    return (xDw0 | xDw1) == 0;
}

/// Composes a U128 from its low and high dwords (signed dwords, read as
/// unsigned).
pub inline fn fromLoHi_128_64x64(dw0: i64, dw1: i64) U128 {
    // Widening goes through u64 so the sign bit is never extended into the high
    // half.
    return U128{ .v = packv(dw0, dw1) };
}

/// Full-width 64*64->128 product (PrimitiveLayer.md Section 4.2).
pub inline fn mul_128_64x64(x: i64, y: i64) U128 {
    return U128{ .v = @as(u128, @as(u64, @bitCast(x))) *% @as(u128, @as(u64, @bitCast(y))) };
}
