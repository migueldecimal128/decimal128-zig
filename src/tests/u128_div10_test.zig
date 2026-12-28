// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const r = @import("../primitive/residue.zig");
const div1e1_q128res_128_magic = @import("../primitive/div_magic.zig").div1e1_q128res_128_magic;
const fromLoHi_128_64x64 = @import("../primitive/u128_arith.zig").fromLoHi_128_64x64;

const TC = struct {
    name: []const u8,
    n: u128,
    expected_q: u128,
    expected_residue: r.Residue,
};

const tcs = [_]TC{
    // Move a case to the top to debug it easily
    .{ .name = "zero", .n = 0, .expected_q = 0, .expected_residue = r.RESIDUE_EXACT },
    .{ .name = "small_exact", .n = 100, .expected_q = 10, .expected_residue = r.RESIDUE_EXACT },
    .{ .name = "small_ltHalf", .n = 102, .expected_q = 10, .expected_residue = r.RESIDUE_LT_HALF },
    .{ .name = "small_half", .n = 105, .expected_q = 10, .expected_residue = r.RESIDUE_HALF },
    .{ .name = "small_gtHalf", .n = 107, .expected_q = 10, .expected_residue = r.RESIDUE_GT_HALF },
    .{ .name = "uint64_boundary", .n = std.math.maxInt(u64), .expected_q = std.math.maxInt(u64) / 10, .expected_residue = r.RESIDUE_HALF },
    .{ .name = "uint128_max", .n = std.math.maxInt(u128), .expected_q = std.math.maxInt(u128) / 10, .expected_residue = r.RESIDUE_HALF },
};

test "testCases" {
    for (tcs) |tc| {
        const qr = div1e1_q128res_128_magic(@bitCast(@as(u64, @truncate(tc.n))), @bitCast(@as(u64, @truncate(tc.n >> 64))));
        const q = fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1).v;
        t.expectEqual(tc.expected_q, q) catch |e| {
            std.debug.print("quotient mismatch: {s}\n", .{tc.name});
            return e;
        };
        try t.expectEqual(tc.expected_residue, qr.residue);
    }
}
