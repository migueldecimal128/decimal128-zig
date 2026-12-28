// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Exhaustively verifies that calcBExpMin / calcBExpMax match the true
// floor/ceil values computed via f64 arithmetic, for every combination of
// bitLen in 0...255 and qExp in -7000...7000, and that the resulting interval
// width is always 0 or 1.

const std = @import("std");
const t = std.testing;
const b = @import("../core/bexp_minmax.zig");

const LOG2_10_DOUBLE: f64 = std.math.log2(10.0);

fn trueBExpMin(bit_len: i64, q_exp: i64) i64 {
    if (bit_len == 0) return 0;
    const x = @as(f64, @floatFromInt(bit_len - 1)) + @as(f64, @floatFromInt(q_exp)) * LOG2_10_DOUBLE;
    return @intFromFloat(@floor(x));
}

fn trueBExpMax(bit_len: i64, q_exp: i64) i64 {
    if (bit_len == 0) return 0;
    const x = @as(f64, @floatFromInt(bit_len)) + @as(f64, @floatFromInt(q_exp)) * LOG2_10_DOUBLE;
    return @as(i64, @intFromFloat(@ceil(x))) - 1;
}

// 256 x 14,001 cases.
test "exhaustive" {
    var bit_len: i64 = 0;
    while (bit_len <= 255) : (bit_len += 1) {
        var q_exp: i64 = -7000;
        while (q_exp <= 7000) : (q_exp += 1) {
            const min1 = b.calcBExpMin(bit_len, q_exp);
            const max1 = b.calcBExpMax(bit_len, q_exp);
            try t.expectEqual(trueBExpMin(bit_len, q_exp), min1);
            try t.expectEqual(trueBExpMax(bit_len, q_exp), max1);
            const delta = max1 - min1;
            try t.expect(delta == 0 or delta == 1);
        }
    }
}
