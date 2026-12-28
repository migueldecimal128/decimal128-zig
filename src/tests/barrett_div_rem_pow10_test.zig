// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const b = @import("../primitive/div_pow10_barrett.zig");
const barrettStep = @import("../primitive/barrett_step.zig").divRem_q64r64_64x64x64_mu_barrettStep;
const pt = @import("../primitive/primitive_tables.zig");
const a = @import("../primitive/u256_addsub.zig");
const m = @import("../primitive/u256_mul.zig");
const U256 = @import("../primitive/u256.zig").U256;

const TC = struct {
    name: []const u8,
    x: []const u8, // decimal string for U256
    pow10: i64,
    expected_q: []const u8, // decimal string for U256
    expected_r: u64,
};

const cases = [_]TC{
    .{ .name = "pow10=1, x=0", .x = "0", .pow10 = 1, .expected_q = "0", .expected_r = 0 },
    .{ .name = "pow10=1, x=10 (exact)", .x = "10", .pow10 = 1, .expected_q = "1", .expected_r = 0 },
    .{ .name = "pow10=1, x=27", .x = "27", .pow10 = 1, .expected_q = "2", .expected_r = 7 },
    .{ .name = "pow10=1, x=9 (less than divisor)", .x = "9", .pow10 = 1, .expected_q = "0", .expected_r = 9 },
    .{ .name = "pow10=1, x=UInt64.max", .x = "18446744073709551615", .pow10 = 1, .expected_q = "1844674407370955161", .expected_r = 5 },
    .{ .name = "pow10=2, x=12345", .x = "12345", .pow10 = 2, .expected_q = "123", .expected_r = 45 },
    .{ .name = "pow10=3, x=1234567890", .x = "1234567890", .pow10 = 3, .expected_q = "1234567", .expected_r = 890 },
    .{ .name = "pow10=4, x=99999 (exact-1)", .x = "99999", .pow10 = 4, .expected_q = "9", .expected_r = 9999 },
    .{ .name = "pow10=4, x=2^128-1 (exercises 54_172 kernel)", .x = "340282366920938463463374607431768211455", .pow10 = 4, .expected_q = "34028236692093846346337460743176821", .expected_r = 1455 },
    .{ .name = "pow10=4, x=2^192-1 (exercises 54_226 kernel)", .x = "6277101735386680763835789423207666416102355444464034512895", .pow10 = 4, .expected_q = "627710173538668076383578942320766641610235544446403451", .expected_r = 2895 },
    .{ .name = "pow10=4, x=10^77-1 (max 77-digit value, exercises 54_256 kernel)", .x = "99999999999999999999999999999999999999999999999999999999999999999999999999999", .pow10 = 4, .expected_q = "9999999999999999999999999999999999999999999999999999999999999999999999999", .expected_r = 9999 },
    .{ .name = "pow10=5, x=10^10 (exact)", .x = "10000000000", .pow10 = 5, .expected_q = "100000", .expected_r = 0 },
    .{ .name = "pow10=6, x=10^12+1", .x = "1000000000001", .pow10 = 6, .expected_q = "1000000", .expected_r = 1 },
    .{ .name = "pow10=7, x=10^15-1", .x = "999999999999999", .pow10 = 7, .expected_q = "99999999", .expected_r = 9999999 },
    .{ .name = "pow10=10, x=10^20", .x = "100000000000000000000", .pow10 = 10, .expected_q = "10000000000", .expected_r = 0 },
    .{ .name = "pow10=13, x=10^26 (exact)", .x = "100000000000000000000000000", .pow10 = 13, .expected_q = "10000000000000", .expected_r = 0 },
    .{ .name = "pow10=10, x=2^128", .x = "340282366920938463463374607431768211456", .pow10 = 10, .expected_q = "34028236692093846346337460743", .expected_r = 1768211456 },
    .{ .name = "pow10=10, x=2^192-1 (exercises 32_192 kernel)", .x = "6277101735386680763835789423207666416102355444464034512895", .pow10 = 10, .expected_q = "627710173538668076383578942320766641610235544446", .expected_r = 4034512895 },
    .{ .name = "pow10=10, x=10^77-1 (max 77-digit value, exercises 54_256 kernel)", .x = "9999999999_9999999999_9999999999_9999999999_9999999999_9999999999_9999999999_9999999", .pow10 = 10, .expected_q = "9999999999999999999999999999999999999999999999999999999999999999999", .expected_r = 9999999999 },
    .{ .name = "pow10=13, x=10^77-1 (max 77-digit value, exercises 54_256 kernel)", .x = "9999999999_9999999999_9999999999_9999999999_9999999999_9999999999_9999999999_9999999", .pow10 = 13, .expected_q = "9999999999999999999999999999999999999999999999999999999999999999", .expected_r = 9999999999999 },
    .{ .name = "pow10=5, x=2^64 (just over 64-bit boundary)", .x = "18446744073709551616", .pow10 = 5, .expected_q = "184467440737095", .expected_r = 51616 },
    .{ .name = "pow10=5, x=2^128 (just over 128-bit boundary)", .x = "340282366920938463463374607431768211456", .pow10 = 5, .expected_q = "3402823669209384634633746074317682", .expected_r = 11456 },
    .{ .name = "pow10=5, x=2^192 (just over 192-bit boundary)", .x = "6277101735386680763835789423207666416102355444464034512896", .pow10 = 5, .expected_q = "62771017353866807638357894232076664161023554444640345", .expected_r = 12896 },
};

fn roundTrip(x: U256, q: U256, r: u64, pow10: i64) !void {
    // q * 10^pow10 + r == x
    const product = m.mul_256_256x64(q.dw0(), q.dw1(), q.dw2(), q.dw3(), pt.pow10_128_dw0(pow10));
    const reconstructed = a.add_256_256x64(product.dw0(), product.dw1(), product.dw2(), product.dw3(), @bitCast(r));
    try t.expectEqual(x.v, reconstructed.v);
}

test "barrettDivPow10" {
    for (cases) |tc| {
        const x = U256.from(tc.x);
        const qr = b.divPow10_q256r64_256_barrett(x.dw0(), x.dw1(), x.dw2(), x.dw3(), tc.pow10);
        const q = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
        const r: u64 = @bitCast(qr.remDw0);
        t.expectEqual(U256.from(tc.expected_q).v, q.v) catch |e| {
            std.debug.print("quotient mismatch for {s}\n", .{tc.name});
            return e;
        };
        try t.expectEqual(tc.expected_r, r);
        try roundTrip(x, q, r, tc.pow10);
    }
}

test "barrettDivPow10_randomized" {
    var rng = s.SplitMix64{ .state = 0x0BA2_2E77_D1F0_0010 };
    var i: usize = 0;
    while (i < 1_000) : (i += 1) {
        const x = U256.new(@bitCast(rng.next()), @bitCast(rng.next()), @bitCast(rng.next()), @bitCast(rng.next()));
        const pow10 = rng.range(1, 13);
        const qr = b.divPow10_q256r64_256_barrett(x.dw0(), x.dw1(), x.dw2(), x.dw3(), pow10);
        const q = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
        const r: u64 = @bitCast(qr.remDw0);
        try t.expect(r < @as(u64, @bitCast(pt.pow10_128_dw0(pow10))));
        try roundTrip(x, q, r, pow10);
    }
}

// MARK: - 64-bit Barrett step and the 128-bit divide (native u128 oracle)

const DW64 = [_]i64{ 0, 1, 9, 10, 99, -1, std.math.minInt(i64), 0x0123_4567_89AB_CDEF, 1_000_000_000_000_000_000 };

const X128 = [_][2]i64{
    .{ 0, 0 },                                         .{ 1, 0 },                      .{ 9, 0 }, .{ 10, 0 }, .{ -1, 0 }, .{ -1, -1 },
    .{ 0x0123_4567_89AB_CDEF, 0x0000_0000_DEAD_BEEF }, .{ -1, 0x0000_FFFF_FFFF_FFFF },
};

test "barrettStep_matchesUnsignedDivRem" {
    var i: i64 = 1;
    while (i <= 13) : (i += 1) {
        const denom = pt.pow5_64(i);
        const mu = pt.BARRETT_POW5_MU[@intCast(i)];
        for (DW64) |dw| {
            const r = barrettStep(dw, denom, mu);
            const u: u64 = @bitCast(dw);
            const dd: u64 = @bitCast(denom);
            try t.expectEqual(u / dd, @as(u64, @bitCast(r.quotDw0)));
            try t.expectEqual(u % dd, @as(u64, @bitCast(r.remDw0)));
        }
    }
}

test "barrettPow10_exactQuotientAndRemainder" {
    for (X128) |xx| {
        const x: u128 = @intCast(s.big128(xx[0], xx[1]));
        var p: i64 = 1;
        while (p <= 13) : (p += 1) {
            const d: u128 = @as(u64, @bitCast(pt.pow10_128_dw0(p)));
            const r = b.divPow10_q128r64_128_barrett(xx[0], xx[1], p);
            try t.expectEqual(@as(s.BI, x / d), s.big128(r.quotDw0, r.quotDw1));
            try t.expectEqual(x % d, @as(u64, @bitCast(r.remDw0)));
        }
    }
}
