//! The U128 core vocabulary (PrimitiveLayer.md §5, D5): the uniformly named
//! operations through which core code expresses all 128-bit arithmetic.
//!
//! The limb forms (`xDw0`, `xDw1`, … — operand-major, ascending per D23) are the
//! uniform-API surface; the bodies reconstruct the native `u128` (free in
//! registers, D-Z2) and operate on it. Arithmetic is wrapping (bit-bucket
//! semantics), matching the native `&+`/`&-`/`&*` these calls replace — in Zig
//! the `+%`/`-%`/`*%` family.

const std = @import("std");
const U128 = @import("u128.zig").U128;
const Diff128Swap = @import("diff128_swap.zig").Diff128Swap;
const verify = @import("../verify.zig").verify;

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
    return U128{ .v = std.math.shl(u128, packv(xDw0, xDw1), n) };
}

pub inline fn shr_128_128(xDw0: i64, xDw1: i64, n: i64) U128 {
    verify((n >= 0) and (n < 128), "");
    return U128{ .v = std.math.shr(u128, packv(xDw0, xDw1), n) };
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

/// −1/0/+1 unsigned 128-bit compare.
pub inline fn cmp_int_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) i64 {
    const x = packv(xDw0, xDw1);
    const y = packv(yDw0, yDw1);
    return if (x < y) -1 else if (x == y) 0 else 1;
}

pub inline fn isZero_bool_128(xDw0: i64, xDw1: i64) bool {
    return (xDw0 | xDw1) == 0;
}

/// Compose a `U128` from signed lo/hi dwords. Widening goes through `u64` so the
/// sign bit is never extended into the high half.
pub inline fn fromLoHi_128_64x64(dw0: i64, dw1: i64) U128 {
    return U128{ .v = packv(dw0, dw1) };
}

/// Full-width 64×64→128 product (PrimitiveLayer.md §4.2).
pub inline fn mul_128_64x64(x: i64, y: i64) U128 {
    return U128{ .v = @as(u128, @as(u64, @bitCast(x))) *% @as(u128, @as(u64, @bitCast(y))) };
}

/// |x − y| and whether the operands were swapped (y > x); branch-free
/// conditional negate via the borrow mask (D14).
pub inline fn subAbs_d128swap_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) Diff128Swap {
    const x = packv(xDw0, xDw1);
    const y = packv(yDw0, yDw1);
    const diff = x -% y;
    const swap = x < y;
    const mask: u128 = if (swap) ~@as(u128, 0) else 0;
    const r = U128{ .v = (diff ^ mask) -% mask };
    return Diff128Swap.from_diff(r, swap);
}

const expectEqual = std.testing.expectEqual;

test "add/sub/mul wrapping" {
    const a = add_128_128x128(-1, -1, 1, 0); // (2^128-1) + 1 == 0
    try expectEqual(@as(i64, 0), a.dw0());
    try expectEqual(@as(i64, 0), a.dw1());
    const m = mul_128_64x64(-1, -1); // (2^64-1)^2
    try expectEqual(@as(i64, 1), m.dw0());
    try expectEqual(@as(i64, @bitCast(@as(u64, 0xFFFF_FFFF_FFFF_FFFE))), m.dw1());
}

test "shifts cross the 64 boundary" {
    const s = shl_128_128(1, 0, 64);
    try expectEqual(@as(i64, 0), s.dw0());
    try expectEqual(@as(i64, 1), s.dw1());
    const r = shr_128_128(0, 1, 64);
    try expectEqual(@as(i64, 1), r.dw0());
    try expectEqual(@as(i64, 0), r.dw1());
}

test "cmp unsigned" {
    try expectEqual(@as(i64, 1), cmp_int_128x128(0, -1, 0, 1)); // hi -1 > hi 1
    try expectEqual(@as(i64, 0), cmp_int_128x128(5, 7, 5, 7));
}

test "subAbs swaps and negates" {
    const d = subAbs_d128swap_128x128(3, 0, 10, 0);
    try expectEqual(true, d.swap);
    try expectEqual(@as(i64, 7), d.diffDw0);
    const e = subAbs_d128swap_128x128(10, 0, 3, 0);
    try expectEqual(false, e.swap);
    try expectEqual(@as(i64, 7), e.diffDw0);
}
