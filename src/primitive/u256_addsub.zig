// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The U256 add/sub/subAbs family (PrimitiveLayer.md Section 4.2), in the D9 full
//! segment grammar op_result_operands. The limb forms (operand-major, ascending per D23)
//! are the uniform-API implementations. Unlike the wrapping U128 vocabulary, the add/sub
//! forms trap where the result must fit: overflow on add, underflow on sub.
//!
//! In Zig: native u256 (D-Z9): additions that must fit trap via @addWithOverflow;
//! add_256_128x128 widens (129-bit max) and cannot overflow. subAbs negates branch-free
//! via the borrow mask (D2).

const U256 = @import("u256.zig").U256;
const Diff128Swap = @import("diff128_swap.zig").Diff128Swap;
const Diff256Swap = @import("diff256_swap.zig").Diff256Swap;
const U128 = @import("u128.zig").U128;
const impossible = @import("../verify.zig").impossible;

inline fn p128(dw0: i64, dw1: i64) u256 {
    return @as(u256, (@as(u128, @as(u64, @bitCast(dw1))) << 64) | @as(u128, @as(u64, @bitCast(dw0))));
}
inline fn p256(d0: i64, d1: i64, d2: i64, d3: i64) u256 {
    return U256.new(d0, d1, d2, d3).v;
}

/// Returns `x + y` as a U256; cannot overflow.
pub fn add_256_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) U256 {
    return U256{ .v = p128(xDw0, xDw1) + p128(yDw0, yDw1) };
}

/// Returns `x + y`, trapping on 256-bit overflow.
pub fn add_256_256x64(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, y: i64) U256 {
    const r = @addWithOverflow(p256(xDw0, xDw1, xDw2, xDw3), @as(u256, @as(u64, @bitCast(y))));
    if (r[1] != 0) {
        impossible("add_256_256x64 overflow");
    }
    return U256{ .v = r[0] };
}

/// Returns `x + y`, trapping on 256-bit overflow.
pub fn add_256_256x128(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, yDw0: i64, yDw1: i64) U256 {
    const r = @addWithOverflow(p256(xDw0, xDw1, xDw2, xDw3), p128(yDw0, yDw1));
    if (r[1] != 0) {
        impossible("add_256_256x128 overflow");
    }
    return U256{ .v = r[0] };
}

/// Returns `x + y`, trapping on 256-bit overflow.
pub fn add_256_256x256(
    xDw0: i64,
    xDw1: i64,
    xDw2: i64,
    xDw3: i64,
    yDw0: i64,
    yDw1: i64,
    yDw2: i64,
    yDw3: i64,
) U256 {
    const r = @addWithOverflow(p256(xDw0, xDw1, xDw2, xDw3), p256(yDw0, yDw1, yDw2, yDw3));
    if (r[1] != 0) {
        impossible("add_256_256x256 overflow");
    }
    return U256{ .v = r[0] };
}

/// Returns `x - y`, trapping on underflow.
pub fn sub_256_256x256(
    xDw0: i64,
    xDw1: i64,
    xDw2: i64,
    xDw3: i64,
    yDw0: i64,
    yDw1: i64,
    yDw2: i64,
    yDw3: i64,
) U256 {
    const r = @subWithOverflow(p256(xDw0, xDw1, xDw2, xDw3), p256(yDw0, yDw1, yDw2, yDw3));
    if (r[1] != 0) {
        impossible("sub_256_256x256 underflow");
    }
    return U256{ .v = r[0] };
}

/// Returns `|x - y|` and whether the operands were swapped (y > x).
/// Branch-free conditional negate; the borrow flag is the swap flag (D14).
pub inline fn subAbs_d128swap_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) Diff128Swap {
    const x = (@as(u128, @as(u64, @bitCast(xDw1))) << 64) | @as(u128, @as(u64, @bitCast(xDw0)));
    const y = (@as(u128, @as(u64, @bitCast(yDw1))) << 64) | @as(u128, @as(u64, @bitCast(yDw0)));
    const diff = x -% y;
    const swap = x < y;
    const mask: u128 = if (swap) ~@as(u128, 0) else 0;
    const r = U128{ .v = (diff ^ mask) -% mask };
    return Diff128Swap.from_diff(r, swap);
}

/// Returns `|x - y|` and whether the operands were swapped (y > x).
/// Single-pass borrow chain + branch-free conditional negate (D2).
pub fn subAbs_d256swap_256x128(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, yDw0: i64, yDw1: i64) Diff256Swap {
    // diff = x − y (mod 2^256), swap = borrow-out; then (diff ^ mask) −% mask
    // negates the diff when swap (D2).
    const x = p256(xDw0, xDw1, xDw2, xDw3);
    const y: u256 = p128(yDw0, yDw1);
    const diff = x -% y;
    const swap = x < y;
    const mask: u256 = if (swap) ~@as(u256, 0) else 0;
    return Diff256Swap.from_diff(U256{ .v = (diff ^ mask) -% mask }, swap);
}

/// Returns `|x - y|` and whether the operands were swapped (y > x).
/// Single-pass borrow chain + branch-free conditional negate (D2).
pub fn subAbs_d256swap_256x256(
    xDw0: i64,
    xDw1: i64,
    xDw2: i64,
    xDw3: i64,
    yDw0: i64,
    yDw1: i64,
    yDw2: i64,
    yDw3: i64,
) Diff256Swap {
    const x = p256(xDw0, xDw1, xDw2, xDw3);
    const y = p256(yDw0, yDw1, yDw2, yDw3);
    const diff = x -% y;
    const swap = x < y;
    const mask: u256 = if (swap) ~@as(u256, 0) else 0;
    return Diff256Swap.from_diff(U256{ .v = (diff ^ mask) -% mask }, swap);
}
