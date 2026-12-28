// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// 128-bit divRem conformance (PrimitiveLayer.md D15), cross-checked against a
// wide-integer oracle. Divisors span < 2^64 (delegates to 128/64) and >= 2^64
// (the normalized single-digit path), plus the x < y short-circuit.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const d = @import("../primitive/u128_divrem.zig");

const MAX: i64 = -1;

const LIMBS = [_]i64{ 0, 1, 2, MAX, std.math.minInt(i64), std.math.maxInt(i64), 0x0123_4567_89AB_CDEF, @bitCast(@as(u64, 0xDEAD_BEEF_CAFE_BABE)) };

test "divRem_128x64_matchesBigInteger" {
    const divisors = [_]i64{ 1, 2, 3, 7, 0xFFFF, 0xFFFF_FFFB, 0x1_0000_0007, @bitCast(@as(u64, 0x8000_0000_0000_0001)), MAX, 1 << 40 };
    for (LIMBS) |x1| {
        for (LIMBS) |x0| {
            const bx = s.big128(x0, x1);
            for (divisors) |y| {
                const r = d.divRem_q128r64_128x64(x0, x1, y);
                try t.expectEqual(bx / s.ubig(y), s.big128(r.quotDw0, r.quotDw1));
                try t.expectEqual(bx % s.ubig(y), s.ubig(r.remDw0));
            }
        }
    }
}

test "divRem_128x128_matchesBigInteger" {
    const divisors = [_][2]i64{
        .{ 1, 0 }, .{ 7, 0 }, .{ MAX, 0 }, // < 2^64
        .{ 0, 1 }, .{ 1, 1 }, .{ MAX, MAX }, // >= 2^64
        .{ 0x1, std.math.minInt(i64) }, // top bit set, s == 0
        .{ 0xCAFE_BABE, 0x0000_0000_DEAD_BEEF }, // mid-range >= 2^64
        .{ 3, 5 },
    };
    for (LIMBS) |x1| {
        for (LIMBS) |x0| {
            const bx = s.big128(x0, x1);
            for (divisors) |y| {
                const by = s.big128(y[0], y[1]);
                const r = d.divRem_q128r128_128x128(x0, x1, y[0], y[1]);
                try t.expectEqual(bx / by, s.big128(r.quotDw0, r.quotDw1));
                try t.expectEqual(bx % by, s.big128(r.remDw0, r.remDw1));
            }
        }
    }
}

test "divisionByZeroTraps" {
    try s.expectTrap("divRem_q128r64_128x64", &.{ 1, 2, 0 });
    try s.expectTrap("divRem_q128r128_128x128", &.{ 1, 2, 0, 0 });
}
