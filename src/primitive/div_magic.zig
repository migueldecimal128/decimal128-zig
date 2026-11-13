//! Divide by 10 via a fixed-reciprocal multiply (D19): the barrettStep pattern
//! with a hardcoded constant. Returns the quotient and the residue categorizing
//! the single discarded digit. Native u128 (D-Z2).

const std = @import("std");
const Quot128Residue = @import("quot128_residue.zig").Quot128Residue;
const U128 = @import("u128.zig").U128;
const mul_256_128x128 = @import("u256_mul.zig").mul_256_128x128;
const residueFromDecimalDigit = @import("residue.zig").residueFromDecimalDigit;

// Divides by 10 via a fixed-reciprocal multiply (the barrettStep pattern with a
// hardcoded constant), returning quotient and the residue of the single discarded
// digit.
pub fn div1e1_q128res_128_magic(xDw0: i64, xDw1: i64) Quot128Residue {
    // magic = 0xCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCD, shift = 3.
    const magicLo: i64 = @bitCast(@as(u64, 0xCCCC_CCCC_CCCC_CCCD));
    const magicHi: i64 = @bitCast(@as(u64, 0xCCCC_CCCC_CCCC_CCCC));
    const shift: u7 = 3;

    // High 128 bits of x * magic, then >> 3, is the quotient.
    const prod = mul_256_128x128(xDw0, xDw1, magicLo, magicHi);
    const quot: u128 = prod.hi() >> shift;
    const x: u128 = (@as(u128, @as(u64, @bitCast(xDw1))) << 64) | @as(u128, @as(u64, @bitCast(xDw0)));
    const diff: u128 = x -% (quot *% 10);
    const residue = residueFromDecimalDigit(@bitCast(@as(u64, @truncate(diff))));
    return Quot128Residue.from_quot(U128{ .v = quot }, residue);
}

test "divide by ten with residue" {
    const r0 = div1e1_q128res_128_magic(100, 0);
    try std.testing.expectEqual(@as(i64, 10), r0.quotDw0);
    try std.testing.expectEqual(@import("residue.zig").RESIDUE_EXACT, r0.residue);
    const r5 = div1e1_q128res_128_magic(105, 0);
    try std.testing.expectEqual(@as(i64, 10), r5.quotDw0);
    try std.testing.expectEqual(@import("residue.zig").RESIDUE_HALF, r5.residue);
    const r7 = div1e1_q128res_128_magic(107, 0);
    try std.testing.expectEqual(@import("residue.zig").RESIDUE_GT_HALF, r7.residue);
}
