// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const u256DivRem128 = @import("../primitive/u256_div.zig").u256DivRem128;
const U256 = @import("../primitive/u256.zig").U256;
const U128 = @import("../primitive/u128.zig").U128;
const a = @import("../primitive/u256_addsub.zig");
const m = @import("../primitive/u256_mul.zig");

const TC = struct {
    name: []const u8,
    x: [4]i64,
    y: u128,
};

const cases = [_]TC{
    .{ .name = "y in 64 bits, small", .x = .{ @bitCast(@as(u64, 0xDEADBEEFCAFEBABE)), 0x12345678, 0x0, 0x0 }, .y = 0xF4243 },
    .{ .name = "y=1 (identity)", .x = .{ @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)) }, .y = 0x1 },
    .{ .name = "y=UInt64.max, x=max256", .x = .{ @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)) }, .y = 0xFFFFFFFFFFFFFFFF },
    .{ .name = "x<y, both 128-bit", .x = .{ 0x23456789ABCDEF01, 0x1, 0x0, 0x0 }, .y = 0x20000000000000000 },
    .{ .name = "x=y, both 128-bit", .x = .{ 0x123456789ABCDEF0, @bitCast(@as(u64, 0xDEADBEEFCAFEBABE)), 0x0, 0x0 }, .y = 0xDEADBEEFCAFEBABE123456789ABCDEF0 },
    .{ .name = "x>y, both 128-bit, exact", .x = .{ 0x0, 0x5, 0x0, 0x0 }, .y = 0x10000000000000000 },
    .{ .name = "x>y, both 128-bit, with remainder", .x = .{ 0x7, 0x100, 0x0, 0x0 }, .y = 0x10000000000000000 },
    .{ .name = "x=2^128-1, y=2^65", .x = .{ @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), 0x0, 0x0 }, .y = 0x20000000000000000 },
    .{ .name = "x=2^128-1, y=2^128-1", .x = .{ @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), 0x0, 0x0 }, .y = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF },
    .{ .name = "knuth y=2^65, x=2^200", .x = .{ 0x0, 0x0, 0x100, 0x0 }, .y = 0x20000000000000000 },
    .{ .name = "knuth y=2^65+1, x=max256", .x = .{ @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)) }, .y = 0x20000000000000001 },
    .{ .name = "knuth y=2^96-1, x=max256", .x = .{ @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)) }, .y = 0xFFFFFFFFFFFFFFFFFFFFFFFF },
    .{ .name = "knuth y=2^96, x=max256 (boundary n=3 vs n=4)", .x = .{ @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)) }, .y = 0x1000000000000000000000000 },
    .{ .name = "knuth y=2^96+1, x=max256 (just over n=4 boundary)", .x = .{ @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)) }, .y = 0x1000000000000000000000001 },
    .{ .name = "knuth y=2^127 (top bit only), x=max256", .x = .{ @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)) }, .y = 0x80000000000000000000000000000000 },
    .{ .name = "knuth y=UInt128.max, x=max256", .x = .{ @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)) }, .y = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF },
    .{ .name = "knuth y=UInt128.max-1, x=max256", .x = .{ @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)) }, .y = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFE },
    .{ .name = "knuth messy n=3", .x = .{ 0xFEDCBA987654321, @bitCast(@as(u64, 0xFEDCBA9876543210)), 0x123456789ABCDEF0, @bitCast(@as(u64, 0xDEADBEEFCAFEBABE)) }, .y = 0x1000000019E3779B97F4A7C15 },
    .{ .name = "knuth messy n=4", .x = .{ 0x6666777788889999, 0x2222333344445555, @bitCast(@as(u64, 0xEEEEFFFF00001111)), @bitCast(@as(u64, 0xAAAABBBBCCCCDDDD)) }, .y = 0xDEADBEEFCAFEBABE9E3779B97F4A7C15 },
    .{ .name = "knuth y=2^96+3, x=y*7", .x = .{ 0x15, 0x0, 0x7, 0x0 }, .y = 0x1000000000000000000000003 },
    .{ .name = "knuth y=10^20, x=y*10", .x = .{ 0x35C9ADC5DEA00000, 0x36, 0x0, 0x0 }, .y = 0x56BC75E2D63100000 },
    .{ .name = "knuth y=10^25, x=y*7 (exact)", .x = .{ @bitCast(@as(u64, 0x9A8C08FA06000000)), 0x39E713, 0x0, 0x0 }, .y = 0x84595161401484A000000 },
    .{ .name = "knuth bitLenDelta=1, n=3", .x = .{ @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)), 0x1, 0x0 }, .y = 0x1000000008000000000000000 },
    .{ .name = "knuth bitLenDelta=1, n=4", .x = .{ 0x0, 0x0, 0x0, @bitCast(@as(u64, 0xFFFFFFFFFFFFFFFF)) }, .y = 0x80000000000000000000000000000000 },
};

fn check(x: U256, y: u128) !void {
    const qr = u256DivRem128(x, U128{ .v = y });
    const q = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
    const r = U128{ .v = @intCast(s.big128(qr.remDw0, qr.remDw1)) };

    // Remainder strictly less than divisor.
    try t.expect(r.v < y);

    // Round-trip invariant: q * y + r == x.
    const yy = U128{ .v = y };
    const product = m.mul_256_256x128(q.dw0(), q.dw1(), q.dw2(), q.dw3(), yy.dw0(), yy.dw1());
    const reconstructed = a.add_256_256x128(product.dw0(), product.dw1(), product.dw2(), product.dw3(), r.dw0(), r.dw1());
    try t.expectEqual(x.v, reconstructed.v);
}

test "testCase" {
    for (cases) |tc| {
        check(U256.new(tc.x[0], tc.x[1], tc.x[2], tc.x[3]), tc.y) catch |e| {
            std.debug.print("failed: {s}\n", .{tc.name});
            return e;
        };
    }
}

test "divRem128_randomized" {
    var rng = s.SplitMix64{ .state = 0x0256_0128_D1F0 };
    var i: usize = 0;
    while (i < 2_000) : (i += 1) {
        const x = U256.new(@bitCast(rng.next()), @bitCast(rng.next()), @bitCast(rng.next()), @bitCast(rng.next()));
        // Random y in (1, u128 max]; force at least one bit set.
        try check(x, @max(rng.nextU128(), 2));
    }
}
