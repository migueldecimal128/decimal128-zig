// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// mulPow10 conformance (PrimitiveLayer.md Section 4.4), cross-checked against
// a wide-integer oracle. A product that fits 256 bits must be exact; one that
// does not must trap (a trap-probe run per trapping case).

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const mp = @import("../primitive/mul_pow10.zig");
const U256 = @import("../primitive/u256.zig").U256;

const MAX: i64 = -1;
const MOD128: s.BI = @as(s.BI, 1) << 128;
const MOD256: s.BI = @as(s.BI, 1) << 256;

const X128 = [_][2]i64{ .{ 0, 0 }, .{ 1, 0 }, .{ MAX, 0 }, .{ MAX, MAX }, .{ 0x0123_4567_89AB_CDEF, 0x0000_0000_DEAD_BEEF }, .{ 0, 1 } };

test "mulPow10_128_128_wrapsMod2pow128" {
    for (X128) |x| {
        var p: i64 = 0;
        while (p <= 38) : (p += 1) {
            try t.expectEqual((s.big128(x[0], x[1]) * s.ten(p)) % MOD128, mp.mulPow10_128_128(x[0], x[1], p).v);
        }
    }
}

test "mulPow10_256_128_fitOrTrap" {
    for (X128) |x| {
        var p: i64 = 0;
        while (p <= 77) : (p += 1) {
            const expected = s.big128(x[0], x[1]) * s.ten(p);
            if (expected < MOD256) {
                try t.expectEqual(expected, mp.mulPow10_256_128(x[0], x[1], p).v);
            } else {
                try s.expectTrap("mulPow10_256_128", &.{ x[0], x[1], p });
            }
        }
    }
}

test "mulPow10_256_256_hiZero_allPaths" {
    // x <= 128 bits: every path here uses an exact multiply, so fit/trap
    // is exact across the full power range.
    for (X128) |x| {
        var p: i64 = 0;
        while (p <= 77) : (p += 1) {
            const expected = s.big128(x[0], x[1]) * s.ten(p);
            if (expected < MOD256) {
                try t.expectEqual(expected, mp.mulPow10_256_256(x[0], x[1], 0, 0, p).v);
            } else {
                try s.expectTrap("mulPow10_256_256", &.{ x[0], x[1], 0, 0, p });
            }
        }
    }
}

test "mulPow10_256_256_wideX_smallPow_exact" {
    // x > 128 bits, pow <= 38: routes through exact 256x64 / 256x128.
    const wide = [_]U256{
        U256.new(MAX, MAX, 1, 0),
        U256.new(0x1234, 0x5678, 0x9ABC, 0),
        U256.new(MAX, MAX, MAX, 0),
        U256.new(1, 0, 0, 1),
    };
    for (wide) |x| {
        var p: i64 = 0;
        while (p <= 38) : (p += 1) {
            const expected = @as(s.BI, x.v) * s.ten(p);
            if (expected < MOD256) {
                try t.expectEqual(expected, mp.mulPow10_256_256(x.dw0(), x.dw1(), x.dw2(), x.dw3(), p).v);
            } else {
                try s.expectTrap("mulPow10_256_256", &.{ x.dw0(), x.dw1(), x.dw2(), x.dw3(), p });
            }
        }
    }
}

test "mulPow10_256_256_wideX_bigPow_traps" {
    // x > 2^128 and pow in 39..77: the product exceeds 2^256 (x >= 2^131,
    // 10^39 > 2^129), so mulPow10_256_256 must trap.
    const wide = [_]U256{ U256.new(0x1234, 0x5678, 0x0000_00AB, 0), U256.new(MAX, 0x00FF, 0x000F, 0), U256.new(7, 0, 0, 1) };
    for (wide) |x| {
        var p: i64 = 39;
        while (p <= 77) : (p += 1) {
            try t.expect(@as(s.BI, x.v) * s.ten(p) >= MOD256);
            try s.expectTrap("mulPow10_256_256", &.{ x.dw0(), x.dw1(), x.dw2(), x.dw3(), p });
        }
    }
}
