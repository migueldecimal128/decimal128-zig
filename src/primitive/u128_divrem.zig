//! The 128-bit divRem family (PrimitiveLayer.md §4.2). Zig has a native `u128`
//! (D-Z2), so both forms divide directly — the native divide subsumes the
//! JVM-family Knuth-D dispatch the synth ports need.

const std = @import("std");
const Quot128Rem64 = @import("quot128_rem64.zig").Quot128Rem64;
const Quot128Rem128 = @import("quot128_rem128.zig").Quot128Rem128;
const U128 = @import("u128.zig").U128;
const fromLoHi_128_64x64 = @import("u128_arith.zig").fromLoHi_128_64x64;
const demand = @import("../verify.zig").demand;

/// Returns (x / y, x % y) for a 64-bit divisor; `y` nonzero.
pub inline fn divRem_q128r64_128x64(xDw0: i64, xDw1: i64, y: i64) Quot128Rem64 {
    const yu: u64 = @bitCast(y);
    demand(yu != 0, "division by zero");
    const x = fromLoHi_128_64x64(xDw0, xDw1).v;
    const q = x / @as(u128, yu);
    const r = x % @as(u128, yu);
    return Quot128Rem64.from_quot_rem(U128{ .v = q }, @bitCast(@as(u64, @truncate(r))));
}

/// Returns (x / y, x % y); `y` nonzero (D15).
pub inline fn divRem_q128r128_128x128(xDw0: i64, xDw1: i64, yDw0: i64, yDw1: i64) Quot128Rem128 {
    const y = fromLoHi_128_64x64(yDw0, yDw1).v;
    demand(y != 0, "division by zero");
    const x = fromLoHi_128_64x64(xDw0, xDw1).v;
    return Quot128Rem128.from_quot_rem(U128{ .v = x / y }, U128{ .v = x % y });
}

test "divRem 128 by 64" {
    // (10^20) / 7
    const x = @import("primitive_tables.zig").pow10U128(20);
    const qr = divRem_q128r64_128x64(x.dw0(), x.dw1(), 7);
    const q = fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1).v;
    try std.testing.expectEqual(@as(u128, 100000000000000000000) / 7, q);
    try std.testing.expectEqual(@as(i64, @intCast(@as(u128, 100000000000000000000) % 7)), qr.remDw0);
}

test "divRem 128 by 128" {
    const x = @import("primitive_tables.zig").pow10U128(38);
    const qr = divRem_q128r128_128x128(x.dw0(), x.dw1(), 0, 1); // divide by 2^64
    try std.testing.expectEqual(fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1).v, x.v >> 64);
    try std.testing.expectEqual(fromLoHi_128_64x64(qr.remDw0, qr.remDw1).v, x.v & 0xFFFF_FFFF_FFFF_FFFF);
}
