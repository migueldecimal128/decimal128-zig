// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const d = @import("../primitive/u256_divrem64.zig");
const a = @import("../primitive/u256_addsub.zig");
const m = @import("../primitive/u256_mul.zig");
const U256 = @import("../primitive/u256.zig").U256;

const TC = struct {
    name: []const u8,
    x: [4]i64,
    y0: u64,
};

const cases = [_]TC{
    .{ .name = "y=1, x=0", .x = .{ 0, 0, 0, 0 }, .y0 = 1 },
    .{ .name = "y=1, x=max256", .x = .{ -1, -1, -1, -1 }, .y0 = 1 },
    .{ .name = "x<2^64, exact", .x = .{ 1_000_000, 0, 0, 0 }, .y0 = 1_000 },
    .{ .name = "x<2^64, with remainder", .x = .{ 1_000_007, 0, 0, 0 }, .y0 = 1_000 },
    .{ .name = "x<2^64, x==y", .x = .{ 12345, 0, 0, 0 }, .y0 = 12345 },
    .{ .name = "x<2^64, x<y", .x = .{ 99, 0, 0, 0 }, .y0 = 100 },
    .{ .name = "x<2^64, x==UInt64.max", .x = .{ -1, 0, 0, 0 }, .y0 = 3 },
    .{ .name = "pow2 y=2, x even", .x = .{ @bitCast(@as(u64, 0xFFFF_FFFF_FFFF_FFFE)), 0, 0, 0 }, .y0 = 2 },
    .{ .name = "pow2 y=2, x odd", .x = .{ @bitCast(@as(u64, 0xFFFF_FFFF_FFFF_FFFF)), 0, 0, 0 }, .y0 = 2 },
    .{ .name = "pow2 y=256, x spanning limbs", .x = .{ @bitCast(@as(u64, 0xDEAD_BEEF_CAFE_BABE)), 0x1234_5678, 0, 0 }, .y0 = 256 },
    .{ .name = "pow2 y=2^32, full 256", .x = .{ -1, -1, -1, -1 }, .y0 = 1 << 32 },
    .{ .name = "pow2 y=2^63, x=2^136", .x = .{ 0, 1 << 8, 0, 0 }, .y0 = 1 << 63 },
    .{ .name = "x16 y=3, x=10", .x = .{ 10, 0, 0, 0 }, .y0 = 3 },
    .{ .name = "x16 y=7, x=2^64", .x = .{ 0, 1, 0, 0 }, .y0 = 7 },
    .{ .name = "x16 y=10, x=10^20", .x = .{ 0x6BC7_5E2D_6310_0000, 0x5, 0, 0 }, .y0 = 10 },
    .{ .name = "x16 y=65535 (max 16-bit), x=2^192", .x = .{ 0, 0, 0, 1 }, .y0 = 0xFFFF },
    .{ .name = "x16 y=9999, x=max256", .x = .{ -1, -1, -1, -1 }, .y0 = 9_999 },
    .{ .name = "x32 y=100003 (prime ~17 bits), x=2^64", .x = .{ 0, 1, 0, 0 }, .y0 = 100_003 },
    .{ .name = "x32 y=2^31-1 (Mersenne), x=2^128-1", .x = .{ -1, -1, 0, 0 }, .y0 = 0x7FFF_FFFF },
    .{ .name = "x32 y=UInt32.max, x=2^256-2^192", .x = .{ 0, 0, 0, -1 }, .y0 = 0xFFFF_FFFF },
    .{ .name = "x32 y=0xDEAD_BEEF, x=max256", .x = .{ -1, -1, -1, -1 }, .y0 = 0xDEAD_BEEF },
    .{ .name = "knuth y=2^33, x=2^64", .x = .{ 0, 1, 0, 0 }, .y0 = 1 << 33 },
    .{ .name = "knuth y=2^40-5, x=2^128-ish", .x = .{ 0x2345_6789_ABCD_EF01, @bitCast(@as(u64, 0xABCD_EF01)), 0, 0 }, .y0 = 0xF_FFFF_FFFB },
    .{ .name = "knuth y=UInt64.max, x=max256", .x = .{ -1, -1, -1, -1 }, .y0 = std.math.maxInt(u64) },
    .{ .name = "knuth y=UInt64.max-1, x=max256", .x = .{ -1, -1, -1, -1 }, .y0 = std.math.maxInt(u64) - 1 },
    .{ .name = "knuth y=10^19, x=max256", .x = .{ -1, -1, -1, -1 }, .y0 = 10_000_000_000_000_000_000 },
    .{ .name = "knuth y=arbitrary 64-bit, x spanning all limbs", .x = .{ 0x4444_4444_4444_4444, 0x3333_3333_3333_3333, 0x2222_2222_2222_2222, 0x1111_1111_1111_1111 }, .y0 = 0x9E37_79B9_7F4A_7C15 },
};

test "testCase" {
    for (cases) |tc| {
        const qr = d.divRem_q256r64_256x64(tc.x[0], tc.x[1], tc.x[2], tc.x[3], @bitCast(tc.y0));
        const q = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
        const r: u64 = @bitCast(qr.remDw0);

        // Remainder must be strictly less than the divisor.
        t.expect(r < tc.y0) catch |e| {
            std.debug.print("remainder >= divisor for {s}\n", .{tc.name});
            return e;
        };

        // Round-trip invariant: q * y0 + r == x.
        const prod = m.mul_256_256x64(q.dw0(), q.dw1(), q.dw2(), q.dw3(), @bitCast(tc.y0));
        const reconstructed = a.add_256_256x64(prod.dw0(), prod.dw1(), prod.dw2(), prod.dw3(), @bitCast(r));
        t.expectEqual(U256.new(tc.x[0], tc.x[1], tc.x[2], tc.x[3]).v, reconstructed.v) catch |e| {
            std.debug.print("round-trip failed for {s}\n", .{tc.name});
            return e;
        };
    }
}

const DIVIDENDS = [_][4]i64{
    .{ 0, 0, 0, 0 },
    .{ 12345, 0, 0, 0 },
    .{ -1, 0, 0, 0 },
    .{ 0x0123_4567_89AB_CDEF, 0xCAFE, 0, 0 },
    .{ -1, -1, 0, 0 },
    .{ 0x1111_2222_3333_4444, 0x5555_6666_7777_8888, 0xABCD, 0 },
    .{ -1, -1, -1, 0 },
    .{ -1, -1, -1, -1 },
    .{ 0x0123_4567_89AB_CDEF, @bitCast(@as(u64, 0x89AB_CDEF_0123_4567)), @bitCast(@as(u64, 0xFEDC_BA98_7654_3210)), 0x0011_2233_4455_6677 },
    .{ 1, 0, 0, 1 },
};

const DIVISORS = [_]i64{
    1, 2, 3, 7, 100, 1024, // tiny / power-of-two
    65521, 0xFFFF, // < 2^16 (prime, max16)
    0x1_0000, 1_000_003, 0xFFFF_FFFB, // 2^16 .. < 2^32
    1 << 40, // power-of-two > 2^32
    0x1_0000_0007, // just over 2^32
    @bitCast(@as(u64, 0x8000_0000_0000_0001)), // 64-bit, top bit set
    -1, // 2^64 - 1
    7_237_005_577_332_262_213, // a 63-bit prime
};

test "divRem_matchesBigInteger_acrossAllBranches" {
    for (DIVIDENDS) |x| {
        const bx = s.big256(x[0], x[1], x[2], x[3]);
        for (DIVISORS) |y| {
            const r = d.divRem_q256r64_256x64(x[0], x[1], x[2], x[3], y);
            try t.expectEqual(bx / s.ubig(y), s.big256(r.quotDw0, r.quotDw1, r.quotDw2, r.quotDw3));
            try t.expectEqual(bx % s.ubig(y), s.ubig(r.remDw0));
        }
    }
}

test "divisionByZeroTraps" {
    try s.expectTrap("divRem_q256r64_256x64", &.{ 1, 2, 3, 4, 0 });
}
