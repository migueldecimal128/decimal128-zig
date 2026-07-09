//! Tier 0 (PrimitiveLayer.md §3.2): the irreducible scalar operations.
//!
//! Dword operands cross the uniform API as signed `i64` (D29 — the JVM `long`
//! contract); the `u` op prefix marks the unsigned semantics the bodies apply
//! by reinterpreting the bit pattern (D11). In Zig `@bitCast`/`@intCast`
//! between `i64` and `u64` is the zero-cost reinterpretation; widening to `u128`
//! always goes *through* `u64` so the sign bit is never extended.

const verify = @import("../verify.zig").verify;

inline fn u(a: i64) u64 {
    return @bitCast(a);
}

/// High 64 bits of the unsigned 64×64 product.
pub inline fn umulHi_64_64x64(a: i64, b: i64) i64 {
    const p: u128 = @as(u128, u(a)) * @as(u128, u(b));
    return @bitCast(@as(u64, @truncate(p >> 64)));
}

/// Unsigned 64÷64 quotient.
pub inline fn udiv_64_64x64(a: i64, b: i64) i64 {
    return @bitCast(u(a) / u(b));
}

/// Unsigned 64÷64 remainder.
pub inline fn urem_64_64x64(a: i64, b: i64) i64 {
    return @bitCast(u(a) % u(b));
}

/// −1/0/+1 unsigned compare.
pub inline fn ucmp_int_64x64(a: i64, b: i64) i64 {
    const ua = u(a);
    const ub = u(b);
    return if (ua < ub) -1 else if (ua == ub) 0 else 1;
}

/// Leading zero count; `clz_int_64(0) == 64`.
pub inline fn clz_int_64(a: i64) i64 {
    return @clz(u(a));
}

/// Trailing zero count; `ctz_int_64(0) == 64`.
pub inline fn ctz_int_64(a: i64) i64 {
    return @ctz(u(a));
}

/// Population count (number of set bits).
pub inline fn popcount_int_64(a: i64) i64 {
    return @popCount(u(a));
}

/// Logical right shift; `n` in `0..64`.
pub inline fn ushr_64_64(a: i64, n: i64) i64 {
    verify((n >= 0) and (n < 64), "");
    return @bitCast(u(a) >> @intCast(n));
}

/// High 32 bits of a dword, zero-extended.
pub inline fn hi32_64(dw: i64) i64 {
    return @bitCast(u(dw) >> 32);
}

/// Low 32 bits of a dword, zero-extended.
pub inline fn lo32_64(dw: i64) i64 {
    return @bitCast(u(dw) & 0xFFFF_FFFF);
}

const std = @import("std");
const expectEqual = std.testing.expectEqual;

test "umulHi high product" {
    // (2^64 - 1)^2 >> 64 == 2^64 - 2
    try expectEqual(@as(i64, @bitCast(@as(u64, 0xFFFF_FFFF_FFFF_FFFE))), umulHi_64_64x64(-1, -1));
    try expectEqual(@as(i64, 0), umulHi_64_64x64(123, 456));
}

test "udiv/urem unsigned" {
    try expectEqual(@as(i64, 1), udiv_64_64x64(-1, -1));
    try expectEqual(@as(i64, 0), urem_64_64x64(-1, -1));
    try expectEqual(@as(i64, 3), udiv_64_64x64(7, 2));
    try expectEqual(@as(i64, 1), urem_64_64x64(7, 2));
}

test "ucmp unsigned ordering" {
    // -1 is the largest unsigned value.
    try expectEqual(@as(i64, 1), ucmp_int_64x64(-1, 1));
    try expectEqual(@as(i64, -1), ucmp_int_64x64(1, -1));
    try expectEqual(@as(i64, 0), ucmp_int_64x64(5, 5));
}

test "clz/ctz/popcount edges" {
    try expectEqual(@as(i64, 64), clz_int_64(0));
    try expectEqual(@as(i64, 64), ctz_int_64(0));
    try expectEqual(@as(i64, 0), clz_int_64(-1));
    try expectEqual(@as(i64, 64), popcount_int_64(-1));
    try expectEqual(@as(i64, 63), clz_int_64(1));
}

test "hi32/lo32 split" {
    const v: i64 = @bitCast(@as(u64, 0xDEAD_BEEF_CAFE_1234));
    try expectEqual(@as(i64, 0xDEAD_BEEF), hi32_64(v));
    try expectEqual(@as(i64, 0xCAFE_1234), lo32_64(v));
}
