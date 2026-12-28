// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// fromIntQExp: n * 10^qExp from a signed coefficient and a quantum exponent.
// In range it packs exactly; out of range it is scaleB. The reference for both
// is scaleB (`scaled`) of the parsed integer, compared bit for bit with the
// same flags, in every rounding direction.

const std = @import("std");
const t = std.testing;
const w = @import("../wrapper/decimal128.zig");
const Decimal128 = w.Decimal128;
const DecimalContext = w.DecimalContext;
const DecimalFlags = w.DecimalFlags;
const Rounding = w.Rounding;

const I64_MIN: i64 = std.math.minInt(i64);
const I64_MAX: i64 = std.math.maxInt(i64);
const I32_MIN: i64 = std.math.minInt(i32);
const I32_MAX: i64 = std.math.maxInt(i32);

fn str(x: Decimal128, buf: []u8) []const u8 {
    return x.string(.automatic, buf);
}

fn sameBits(x: Decimal128, y: Decimal128) bool {
    return x.core.ubdLo64 == y.core.ubdLo64 and x.core.ubdHi64 == y.core.ubdHi64;
}

test "fromIntQExpPacksInRange" {
    const Case = struct { n: i64, qExp: i64, want: []const u8 };
    const cases = [_]Case{
        .{ .n = 1234, .qExp = -2, .want = "12.34" },
        .{ .n = -1234, .qExp = -2, .want = "-12.34" },
        .{ .n = 0, .qExp = -2, .want = "0.00" },
        .{ .n = I64_MIN, .qExp = 0, .want = "-9223372036854775808" },
        .{ .n = I64_MAX, .qExp = 6111, .want = "9.223372036854775807E+6129" },
        .{ .n = -1, .qExp = -6176, .want = "-1E-6176" },
    };
    var buf: [64]u8 = undefined;
    for (cases) |c| {
        const x = Decimal128.fromIntQExp(c.n, c.qExp);
        try t.expectEqualStrings(c.want, str(x, &buf));
        try t.expectEqual(c.qExp, x.quantumExponent());
    }
    try t.expect(!Decimal128.fromIntQExp(0, -2).isSignNegative());
}

test "fromIntQExpOutOfRange" {
    var buf: [64]u8 = undefined;
    var c = DecimalContext.ieee754();
    var x = c.fromIntQExp(5, 6112);
    try t.expectEqualStrings("5.0E+6112", str(x, &buf));
    try t.expect(c.raisedFlags().isEmpty());

    x = c.fromIntQExp(1, 6200);
    try t.expect(x.isInfinite() and !x.isSignNegative());
    try t.expect(c.raisedFlags().contains(DecimalFlags.overflow));
    try t.expect(c.raisedFlags().contains(DecimalFlags.inexact));

    c.clearFlags();
    x = c.fromIntQExp(15, -6177);
    try t.expectEqualStrings("2E-6176", str(x, &buf));
    try t.expect(c.raisedFlags().contains(DecimalFlags.underflow));
    try t.expect(c.raisedFlags().contains(DecimalFlags.inexact));

    x = Decimal128.fromIntQExp(-1, I64_MAX);
    try t.expect(x.isInfinite() and x.isSignNegative());
    try t.expect(Decimal128.fromIntQExp(1, I64_MIN).isZero());
}

test "fromIntQExpMatchesScaleB" {
    const ns = [_]i64{
        0,                   1,  -1, 9,   -10, 1234, -1234, 999999999999999999, I64_MAX, -I64_MAX, I64_MIN,
        5000000000000000000, 15, 25, -35,
    };
    const qs = [_]i64{
        I64_MIN, I32_MIN, -100000, -6200, -6195, -6177, -6176, -6175, -2,     0,       2,       6100, 6110,
        6111,    6112,    6125,    6129,  6130,  6145,  6146,  6200,  100000, I32_MAX, I64_MAX,
    };
    const dirs = [_]Rounding{
        .tiesToEven, .tiesToAway, .towardZero, .towardPositive, .towardNegative, .awayFromZero, .round05Up,
    };
    var nbuf: [32]u8 = undefined;
    for (ns) |n| {
        const parsed = Decimal128.parse(try std.fmt.bufPrint(&nbuf, "{d}", .{n})).?;
        for (qs) |q| {
            for (dirs) |r| {
                var got = DecimalContext.init(r);
                var want = DecimalContext.init(r);
                const x = got.fromIntQExp(n, q);
                const y = want.scaled(parsed, q);
                if (!sameBits(x, y) or got.raisedFlags().rawValue != want.raisedFlags().rawValue) {
                    std.debug.print("n={d} qExp={d} {s}: flags {d}, scaleB flags {d}\n", .{ n, q, @tagName(r), got.raisedFlags().rawValue, want.raisedFlags().rawValue });
                    return error.TestUnexpectedResult;
                }
            }
            try t.expect(sameBits(Decimal128.fromIntQExp(n, q), parsed.scaled(q)));
        }
    }
}
