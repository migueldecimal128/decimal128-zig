// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// The 8-digit path of d128_format (a coefficient below 10^8, qExp from -6 to 0, auto
// and engineering styles) against the general writer (renderDecimalFull), text and
// length.

const std = @import("std");
const t = std.testing;
const d = @import("../core/d128.zig");
const D128 = d.D128;
const nc = @import("../core/d128_non_computational.zig");
const logb = @import("../core/d128_logb_scaleb.zig");
const print = @import("../core/d128_print.zig");

// Compares d128_format with renderDecimalFull for each coefficient, at every qExp from
// -7 to 1 (the range and one past each end), both signs, auto and engineering; returns
// the number of values checked. On the 8-digit path a coefficient below 200000 writes
// nothing past out[15].
fn compare(coefficients: []const i64) !usize {
    var want: [64]u8 = undefined;
    var got: [64]u8 = undefined;
    var checked: usize = 0;
    for ([_]i64{ print.FORMAT_AUTO, print.FORMAT_ENGINEERING }) |style| {
        var qExp: i64 = -7;
        while (qExp <= 1) : (qExp += 1) {
            for (coefficients) |c| {
                const plus = logb.d128_fromInt64QExp_ctxnull(c, qExp, null);
                for ([_]D128{ plus, nc.d128_negate(plus) }) |x| {
                    const wantLen: usize = @intCast(print.renderDecimalFull(&want, x, style));
                    @memset(got[16..], 0xAA);
                    const gotLen: usize = @intCast(print.d128_format(&got, x, style));
                    if (gotLen != wantLen or !std.mem.eql(u8, want[0..wantLen], got[0..gotLen])) {
                        std.debug.print("style {d} c {d} qExp {d}: want {s}, format {s}\n", .{ style, c, qExp, want[0..wantLen], got[0..gotLen] });
                        return error.TestUnexpectedResult;
                    }
                    try t.expectEqual(@as(u8, 0), got[gotLen]);
                    if (c < 200_000 and qExp >= -6 and qExp <= 0) {
                        for (got[16..]) |b| try t.expectEqual(@as(u8, 0xAA), b);
                    }
                    checked += 1;
                }
            }
        }
    }
    return checked;
}

test "everyCoefficientBelow200000" {
    const coefficients = try t.allocator.alloc(i64, 200_000);
    defer t.allocator.free(coefficients);
    for (coefficients, 0..) |*c, i| c.* = @intCast(i);
    const checked = try compare(coefficients);
    try t.expectEqual(@as(usize, 200_000 * 9 * 2 * 2), checked);
}

// The edges of each power of ten to 10^9, and pseudo-random coefficients below 10^8.
test "powerOfTenEdgesAndRandomCoefficients" {
    const coefficients = try t.allocator.alloc(i64, 10 * 7 + 100_000);
    defer t.allocator.free(coefficients);
    var n: usize = 0;
    var p: i64 = 1;
    var k: usize = 0;
    while (k <= 9) : (k += 1) {
        var e: i64 = -3;
        while (e <= 3) : (e += 1) {
            if (p + e >= 0) {
                coefficients[n] = p + e;
                n += 1;
            }
        }
        p *= 10;
    }
    var r: u64 = 0x9E3779B97F4A7C15;
    var i: usize = 0;
    while (i < 100_000) : (i += 1) {
        r ^= r << 13;
        r ^= r >> 7;
        r ^= r << 17;
        coefficients[n] = @intCast(r % 100_000_000);
        n += 1;
    }
    _ = try compare(coefficients[0..n]);
}
