//! The 128-bit divRem family (PrimitiveLayer.md §4.2). Zig has a native `u128`
//! (D-Z2), so both forms divide directly — the native divide subsumes the
//! JVM-family Knuth-D dispatch the synth ports need.

const std = @import("std");
const Quot128Rem64 = @import("quot128_rem64.zig").Quot128Rem64;
const Quot128Rem128 = @import("quot128_rem128.zig").Quot128Rem128;
const U128 = @import("u128.zig").U128;
const fromLoHi_128_64x64 = @import("u128_arith.zig").fromLoHi_128_64x64;
const demand = @import("../verify.zig").demand;
const verify = @import("../verify.zig").verify;
const mgDiv = @import("reciprocal_div_mg.zig");

/// Returns (x / y, x % y) for a 64-bit divisor; `y` nonzero.
pub inline fn divRem_q128r64_128x64(xDw0: i64, xDw1: i64, y: i64) Quot128Rem64 {
    const yu: u64 = @bitCast(y);
    demand(yu != 0, "division by zero");
    const x = fromLoHi_128_64x64(xDw0, xDw1).v;
    const q = x / @as(u128, yu);
    const r = x % @as(u128, yu);
    return Quot128Rem64.from_quot_rem(U128{ .v = q }, @bitCast(@as(u64, @truncate(r))));
}

/// Returns (x / y, x % y) for a 192-bit dividend (xDw2:xDw1:xDw0) and a 64-bit
/// divisor, when the quotient fits 128 bits (PrimitiveLayer.md D54). Precondition:
/// xDw2 <u y, which is exactly that bound and also excludes y == 0. Two quotient
/// words, high first: one M&G reciprocal build + two DIV2BY1 steps (the native
/// u128 / u64 lowers to a __udivti3 call on arm64, measured slower).
pub inline fn divRem_q128r64_192x64(xDw0: i64, xDw1: i64, xDw2: i64, y: i64) Quot128Rem64 {
    const d: u64 = @bitCast(y);
    const x0: u64 = @bitCast(xDw0);
    const x1: u64 = @bitCast(xDw1);
    const x2: u64 = @bitCast(xDw2);
    verify(x2 < d, "quotient exceeds 128 bits");
    const shift: u6 = @intCast(@clz(d));
    const dn = d << shift;
    const v = mgDiv.vReciprocal_64_64_mg(@bitCast(dn));
    var n2 = x2;
    var n1 = x1;
    var n0 = x0;
    if (shift != 0) {
        const rs: u6 = @intCast(@as(u7, 64) - shift);
        n2 = (x2 << shift) | (x1 >> rs);
        n1 = (x1 << shift) | (x0 >> rs);
        n0 = x0 << shift;
    }
    const s1 = mgDiv.divRem_q64r64_128x64x64_v_mg(@bitCast(n2), @bitCast(n1), @bitCast(dn), v);
    const s0 = mgDiv.divRem_q64r64_128x64x64_v_mg(s1.remDw0, @bitCast(n0), @bitCast(dn), v);
    const r: u64 = @as(u64, @bitCast(s0.remDw0)) >> shift;
    return Quot128Rem64.new(s0.quotDw0, s1.quotDw0, @bitCast(r));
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
