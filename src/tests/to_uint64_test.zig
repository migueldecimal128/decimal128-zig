// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// d128_toUInt64TowardZero_ctxnull: truncate toward zero to u64; returns 0 and
// raises invalidOperation out of [0, u64 max]. Quiet on a discarded fraction
// (the non-exact toward-zero form, mirroring d128_toInt64TowardZero_ctxnull).
// See d128_to_integral.zig.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const ti = @import("../core/d128_to_integral.zig");
const Context = @import("../core/context.zig").Context;
const Flags = @import("../core/flags.zig").Flags;
const Exception754 = @import("../core/exception754.zig").Exception754;

fn u(x: []const u8) u64 {
    return ti.d128_toUInt64TowardZero_ctxnull(s.dec(x), null);
}

test "toUInt64_valid" {
    try t.expectEqual(@as(u64, 0), u("0"));
    try t.expectEqual(@as(u64, 0), u("-0")); // -0 -> 0
    try t.expectEqual(@as(u64, 1), u("1"));
    try t.expectEqual(@as(u64, 3), u("3.7")); // truncates toward zero
    try t.expectEqual(@as(u64, 0), u("-0.3")); // (-1, 0] -> 0
    try t.expectEqual(@as(u64, 255), u("255"));
    try t.expectEqual(@as(u64, 1000), u("1E3")); // coeff × 10^qExp
    try t.expectEqual(@as(u64, 9223372036854775807), u("9223372036854775807")); // i64 max
    try t.expectEqual(@as(u64, 9223372036854775808), u("9223372036854775808")); // > i64 max, valid unsigned
    try t.expectEqual(@as(u64, 10000000000000000000), u("10000000000000000000")); // 1e19 < 2^64
    try t.expectEqual(@as(u64, 18446744073709551615), u("18446744073709551615")); // u64 max
    try t.expectEqual(@as(u64, 18446744073709551615), u("18446744073709551615.9")); // truncates to max
}

test "toUInt64_invalid_returnsZeroAndSignals" {
    for ([_][]const u8{ "-1", "-3.7", "18446744073709551616", "1E20", "1E100", "NaN", "Infinity", "-Infinity" }) |x| {
        var flags = Flags.new();
        var ctx = Context.ieee754(&flags);
        try t.expectEqual(@as(u64, 0), ti.d128_toUInt64TowardZero_ctxnull(s.dec(x), &ctx));
        try t.expect(ctx.isSet(Exception754.INVALID_OPERATION));
    }
}

test "toUInt64_inRangeDoesNotSignalInvalid" {
    var flags = Flags.new();
    var ctx = Context.ieee754(&flags);
    _ = ti.d128_toUInt64TowardZero_ctxnull(s.dec("18446744073709551615"), &ctx);
    _ = ti.d128_toUInt64TowardZero_ctxnull(s.dec("3.7"), &ctx); // fraction discarded quietly
    try t.expect(!ctx.isSet(Exception754.INVALID_OPERATION));
}
