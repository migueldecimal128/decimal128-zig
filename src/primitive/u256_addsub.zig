//! The U256 add/sub/subAbs family (PrimitiveLayer.md §4.2). Native `u256`
//! (D-Z9): additions that must fit trap via `@addWithOverflow`; `add_256_128x128`
//! widens (129-bit max) and cannot overflow. subAbs negates branch-free via the
//! borrow mask (D2).

const std = @import("std");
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

/// 128 + 128 → 256 (never overflows: result is at most 129 bits).
pub fn add_256_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) U256 {
    return U256{ .v = p128(xDw0, xDw1) + p128(yDw0, yDw1) };
}

pub fn add_256_256x64(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, y: i64) U256 {
    const r = @addWithOverflow(p256(xDw0, xDw1, xDw2, xDw3), @as(u256, @as(u64, @bitCast(y))));
    if (r[1] != 0) {
        impossible("add_256_256x64 overflow");
    }
    return U256{ .v = r[0] };
}

pub fn add_256_256x128(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, yDw0: i64, yDw1: i64) U256 {
    const r = @addWithOverflow(p256(xDw0, xDw1, xDw2, xDw3), p128(yDw0, yDw1));
    if (r[1] != 0) {
        impossible("add_256_256x128 overflow");
    }
    return U256{ .v = r[0] };
}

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

/// |x − y| and whether the operands were swapped (y > x); branch-free
/// conditional negate via the borrow mask (D14).
pub inline fn subAbs_d128swap_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) Diff128Swap {
    const x = (@as(u128, @as(u64, @bitCast(xDw1))) << 64) | @as(u128, @as(u64, @bitCast(xDw0)));
    const y = (@as(u128, @as(u64, @bitCast(yDw1))) << 64) | @as(u128, @as(u64, @bitCast(yDw0)));
    const diff = x -% y;
    const swap = x < y;
    const mask: u128 = if (swap) ~@as(u128, 0) else 0;
    const r = U128{ .v = (diff ^ mask) -% mask };
    return Diff128Swap.from_diff(r, swap);
}

// Shared body (§3.4): diff = x − y (mod 2^256), swap = borrow-out; then
// (diff ^ mask) −% mask negates the diff when swap (D2).
inline fn subAbs(x: u256, y: u256) Diff256Swap {
    const diff = x -% y;
    const swap = x < y;
    const mask: u256 = if (swap) ~@as(u256, 0) else 0;
    return Diff256Swap.from_diff(U256{ .v = (diff ^ mask) -% mask }, swap);
}

pub fn subAbs_d256swap_256x128(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, yDw0: i64, yDw1: i64) Diff256Swap {
    return subAbs(p256(xDw0, xDw1, xDw2, xDw3), p128(yDw0, yDw1));
}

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
    return subAbs(p256(xDw0, xDw1, xDw2, xDw3), p256(yDw0, yDw1, yDw2, yDw3));
}

const expectEqual = std.testing.expectEqual;

test "add 128+128 carries into dw2" {
    const r = add_256_128x128(-1, -1, 1, 0); // (2^128-1) + 1 == 2^128
    try expectEqual(U256.new(0, 0, 1, 0).v, r.v);
}

test "add/sub 256 round-trip" {
    const a = add_256_256x64(-1, 0, 0, 0, 1); // 2^64-1 + 1
    try expectEqual(U256.new(0, 1, 0, 0).v, a.v);
    const s = sub_256_256x256(0, 1, 0, 0, 1, 0, 0, 0); // 2^64 - 1
    try expectEqual(U256.new(-1, 0, 0, 0).v, s.v);
}

test "subAbs swaps and negates" {
    const d = subAbs_d256swap_256x256(3, 0, 0, 0, 10, 0, 0, 0);
    try expectEqual(true, d.swap);
    try expectEqual(U256.new(7, 0, 0, 0).v, d.diff256().v);
    const e = subAbs_d256swap_256x256(10, 0, 0, 0, 3, 0, 0, 0);
    try expectEqual(false, e.swap);
    try expectEqual(U256.new(7, 0, 0, 0).v, e.diff256().v);
}
