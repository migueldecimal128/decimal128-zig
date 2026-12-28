// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The U256 mul family (PrimitiveLayer.md Section 4.2), in the D9 full segment grammar.
//! The limb forms (operand-major, ascending per D23) are the uniform-API
//! implementations; ops trap where the result must fit. mul_256_128x64 has no core
//! consumer (the D21 test), so it is Primitive-interior only (PrimitiveLayer.md Section
//! 3.4), consumed by mulPow10_256_256.
//!
//! In Zig: native u256 (D-Z2/D-Z9): the widening 128x128->256 is a plain native product;
//! the wider forms use @mulWithOverflow and trap where the result must fit.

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

/// Returns `x * y`; the result fits in 192 bits by construction.
///
/// Primitive-interior helper (Section 3.4, D21 test): no core consumes it, so it
/// has no limb form and is `internal` -- invisible outside the module.
pub fn mul_256_128x64(xDw0: i64, xDw1: i64, y: i64) U256 {
    return U256{ .v = p128(xDw0, xDw1) *% u64x(y) };
}

/// Returns the full-width 128*128->256 product.
pub fn mul_256_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) U256 {
    return U256{ .v = p128(xDw0, xDw1) *% p128(yDw0, yDw1) };
}

/// Returns `x * y`, trapping if the result exceeds 2^256.
pub fn mul_256_256x64(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, y: i64) U256 {
    const r = @mulWithOverflow(p256(xDw0, xDw1, xDw2, xDw3), u64x(y));
    if (r[1] != 0) {
        impossible("mul_256_256x64 overflow");
    }
    return U256{ .v = r[0] };
}

/// Returns `x * y`, trapping if the result exceeds 2^256.
pub fn mul_256_256x128(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, yDw0: i64, yDw1: i64) U256 {
    const r = @mulWithOverflow(p256(xDw0, xDw1, xDw2, xDw3), p128(yDw0, yDw1));
    if (r[1] != 0) {
        impossible("mul_256_256x128 overflow");
    }
    return U256{ .v = r[0] };
}

/// Returns `x * y`, trapping if the result exceeds 2^256.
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
