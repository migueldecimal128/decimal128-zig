// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! ASCII_4_DIGIT_TABLE[n] is the four ASCII digits of n < 10^4 with leading zeros,
//! the thousands in the low byte, 40 KB, built at compile time. Every digit the
//! library prints comes from it, four at a time: two entries make the eight-digit lane
//! of d128_print.zig, and storeAscii4Digits writes four digits in one store.

const std = @import("std");

pub const ASCII_4_DIGIT_TABLE: [10000]u32 = blk: {
    @setEvalBranchQuota(100000);
    var t: [10000]u32 = undefined;
    for (&t, 0..) |*e, n| {
        const d0: u32 = n / 1000;
        const d1: u32 = n / 100 % 10;
        const d2: u32 = n / 10 % 10;
        const d3: u32 = n % 10;
        e.* = (0x30 + d0) | ((0x30 + d1) << 8) | ((0x30 + d2) << 16) | ((0x30 + d3) << 24);
    }
    break :blk t;
};

/// The four ASCII digits of n < 10^4, the first in the low byte.
pub inline fn ascii4Digits(n: u64) u32 {
    return ASCII_4_DIGIT_TABLE[@intCast(n)];
}

/// Writes the four digits of n < 10^4 to p[0..3], the first at p[0], in one store on
/// any host byte order.
pub inline fn storeAscii4Digits(p: *[4]u8, n: u64) void {
    std.mem.writeInt(u32, p, ASCII_4_DIGIT_TABLE[@intCast(n)], .little);
}
