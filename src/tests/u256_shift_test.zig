// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const u = @import("../primitive/u256.zig");
const U256 = u.U256;

const MAX: i64 = -1;

const S = [_]U256{
    U256.new(0, 0, 0, 0),
    U256.new(1, 0, 0, 0),
    U256.new(MAX, MAX, MAX, MAX),
    U256.new(0x0123_4567_89AB_CDEF, @bitCast(@as(u64, 0x89AB_CDEF_0123_4567)), @bitCast(@as(u64, 0xDEAD_BEEF_CAFE_BABE)), 0x42),
    U256.new(MAX, 0, MAX, 0),
};

test "shr_acrossAllBoundaries" {
    const counts = [_]i64{ 0, 1, 7, 63, 64, 65, 127, 128, 129, 191, 200, 255 };
    for (S) |x| {
        for (counts) |n| {
            try t.expectEqual(x.v >> @intCast(n), u.shr_256_256(x.dw0(), x.dw1(), x.dw2(), x.dw3(), n).v);
        }
    }
}

test "shl1_and_shr1" {
    for (S) |x| {
        try t.expectEqual((@as(s.BI, x.v) << 1) % (@as(s.BI, 1) << 256), u.shl1_256_256(x.dw0(), x.dw1(), x.dw2(), x.dw3()).v);
        try t.expectEqual(x.v >> 1, u.shr1_256_256(x.dw0(), x.dw1(), x.dw2(), x.dw3()).v);
    }
}
