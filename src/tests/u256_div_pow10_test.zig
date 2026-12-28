// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const r = @import("../primitive/residue.zig");
const U256 = @import("../primitive/u256.zig").U256;
const div_256_pow10_q128res = @import("../core/div_pow10.zig").div_256_pow10_q128res;

const TC = struct {
    dividend: []const u8,
    pow10: i64,
    quotient: []const u8,
    residue: r.Residue,
};

const tcs = [_]TC{
    .{ .dividend = "0", .pow10 = 0, .quotient = "0", .residue = r.RESIDUE_EXACT },
    .{ .dividend = "1234", .pow10 = 0, .quotient = "1234", .residue = r.RESIDUE_EXACT },
    .{ .dividend = "1230", .pow10 = 1, .quotient = "123", .residue = r.RESIDUE_EXACT },
    .{ .dividend = "1231", .pow10 = 1, .quotient = "123", .residue = r.RESIDUE_LT_HALF },
    .{ .dividend = "1234", .pow10 = 1, .quotient = "123", .residue = r.RESIDUE_LT_HALF },
    .{ .dividend = "1235", .pow10 = 1, .quotient = "123", .residue = r.RESIDUE_HALF },
    .{ .dividend = "1236", .pow10 = 1, .quotient = "123", .residue = r.RESIDUE_GT_HALF },
    .{ .dividend = "1239", .pow10 = 1, .quotient = "123", .residue = r.RESIDUE_GT_HALF },
    .{ .dividend = "1234000", .pow10 = 3, .quotient = "1234", .residue = r.RESIDUE_EXACT },
    .{ .dividend = "1234001", .pow10 = 3, .quotient = "1234", .residue = r.RESIDUE_LT_HALF },
    .{ .dividend = "1234499", .pow10 = 3, .quotient = "1234", .residue = r.RESIDUE_LT_HALF },
    .{ .dividend = "1234500", .pow10 = 3, .quotient = "1234", .residue = r.RESIDUE_HALF },
    .{ .dividend = "1234501", .pow10 = 3, .quotient = "1234", .residue = r.RESIDUE_GT_HALF },
    .{ .dividend = "1234999", .pow10 = 3, .quotient = "1234", .residue = r.RESIDUE_GT_HALF },
    .{ .dividend = "12345678901234567890000000000000000000", .pow10 = 19, .quotient = "1234567890123456789", .residue = r.RESIDUE_EXACT },
    .{ .dividend = "12345678901234567890000000000000000001", .pow10 = 19, .quotient = "1234567890123456789", .residue = r.RESIDUE_LT_HALF },
    .{ .dividend = "12345678901234567895000000000000000000", .pow10 = 19, .quotient = "1234567890123456789", .residue = r.RESIDUE_HALF },
    .{ .dividend = "12345678901234567899999999999999999999", .pow10 = 19, .quotient = "1234567890123456789", .residue = r.RESIDUE_GT_HALF },
    .{ .dividend = "1234567890123456789012345678901234567890", .pow10 = 1, .quotient = "123456789012345678901234567890123456789", .residue = r.RESIDUE_EXACT },
    .{ .dividend = "1234567890123456789012345678901234567895", .pow10 = 1, .quotient = "123456789012345678901234567890123456789", .residue = r.RESIDUE_HALF },
    .{ .dividend = "1234567890123456789012345678901234567899", .pow10 = 1, .quotient = "123456789012345678901234567890123456789", .residue = r.RESIDUE_GT_HALF },
    .{ .dividend = "999999999999999999999999999999999999999999999999999999999", .pow10 = 19, .quotient = "99999999999999999999999999999999999999", .residue = r.RESIDUE_GT_HALF },
    .{ .dividend = "999999999999999999999999999999999999995000000000000000000", .pow10 = 19, .quotient = "99999999999999999999999999999999999999", .residue = r.RESIDUE_HALF },
    .{ .dividend = "999999999999999999999999999999999999990000000000000000000", .pow10 = 19, .quotient = "99999999999999999999999999999999999999", .residue = r.RESIDUE_EXACT },
    .{ .dividend = "9999999999999999999999999999999999999999999999999999999999", .pow10 = 20, .quotient = "99999999999999999999999999999999999999", .residue = r.RESIDUE_GT_HALF },
    .{ .dividend = "99999999999999999999999999999999999999999999999999999999999999999999999999999", .pow10 = 39, .quotient = "99999999999999999999999999999999999999", .residue = r.RESIDUE_GT_HALF },
    .{ .dividend = "99999999999999999999999999999999999999999999999999999999999999999999999999999", .pow10 = 43, .quotient = "9999999999999999999999999999999999", .residue = r.RESIDUE_GT_HALF },
    .{ .dividend = "99999999999999999999999999999999995000000000000000000000000000000000000000000", .pow10 = 43, .quotient = "9999999999999999999999999999999999", .residue = r.RESIDUE_HALF },
    .{ .dividend = "99999999999999999999999999999999990000000000000000000000000000000000000000000", .pow10 = 43, .quotient = "9999999999999999999999999999999999", .residue = r.RESIDUE_EXACT },
};

test "testU256DivPow10" {
    for (tcs) |tc| {
        const qr = div_256_pow10_q128res(U256.from(tc.dividend), tc.pow10);
        const expected = try std.fmt.parseInt(u128, tc.quotient, 10);
        t.expectEqual(@as(s.BI, expected), s.big128(qr.quotDw0, qr.quotDw1)) catch |e| {
            std.debug.print("quotient mismatch: dividend={s} pow10={d}\n", .{ tc.dividend, tc.pow10 });
            return e;
        };
        try t.expectEqual(tc.residue, qr.residue);
    }
}
