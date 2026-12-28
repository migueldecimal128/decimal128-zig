// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
// Decode tests for the decimal64 (DPD) decoder `d128_from_dpd64`.
//
// decimal64 is a strict subset of decimal128, so decoding a 64-bit word is exact:
// the resulting D128 must be bitwise-equal to the same value built from the Core
// factories. There is no decimal64 encoder (decode-only scope), so each case pairs
// a hand-derived 64-bit pattern with its expected D128 rather than round-tripping.

const d = @import("../core/d128.zig");
const D128 = d.D128;
const c = @import("../core/d128_codec_dpd.zig");

const TC = struct { name: []const u8, bits: u64, expected: D128 };

test "decodeAllCases" {
    const cases = [_]TC{
        .{ .name = "one", .bits = 0x2238_0000_0000_0001, .expected = d.decimalFNZ_64x64(false, 0, 1, 0) },
        .{ .name = "negOne", .bits = 0xA238_0000_0000_0001, .expected = d.decimalFNZ_64x64(true, 0, 1, 0) },
        .{ .name = "seven", .bits = 0x2238_0000_0000_0007, .expected = d.decimalFNZ_64x64(false, 0, 7, 0) },
        .{ .name = "thousand", .bits = 0x2238_0000_0000_0400, .expected = d.decimalFNZ_64x64(false, 0, 1000, 0) },
        .{ .name = "oneDotZeroZero", .bits = 0x2230_0000_0000_0080, .expected = d.decimalFNZ_64x64(false, -2, 100, 0) },
        .{ .name = "tenToThe15_leadingDigit", .bits = 0x2638_0000_0000_0000, .expected = d.decimalFNZ_64x64(false, 0, 1_000_000_000_000_000, 0) },
        .{ .name = "caseB_nineLeading", .bits = 0x6E38_0000_0000_0000, .expected = d.decimalFNZ_64x64(false, 0, 9_000_000_000_000_000, 0) },
        .{ .name = "posZero_q0", .bits = 0x2238_0000_0000_0000, .expected = d.d128_zero(false, 0) },
        .{ .name = "negZero_q0", .bits = 0xA238_0000_0000_0000, .expected = d.d128_zero(true, 0) },
        .{ .name = "posInfinity", .bits = 0x7800_0000_0000_0000, .expected = d.d128_infinity(false) },
        .{ .name = "negInfinity", .bits = 0xF800_0000_0000_0000, .expected = d.d128_infinity(true) },
        .{ .name = "posQNaN", .bits = 0x7C00_0000_0000_0000, .expected = d.d128_nan_64x64(false, false, 0, 0) },
        .{ .name = "posSNaN", .bits = 0x7E00_0000_0000_0000, .expected = d.d128_nan_64x64(false, true, 0, 0) },
        .{ .name = "negQNaN", .bits = 0xFC00_0000_0000_0000, .expected = d.d128_nan_64x64(true, false, 0, 0) },
        .{ .name = "qnan_payload_5", .bits = 0x7C00_0000_0000_0005, .expected = d.d128_nan_64x64(false, false, 5, 0) },
        .{ .name = "qnan_payload_1000", .bits = 0x7C00_0000_0000_0400, .expected = d.d128_nan_64x64(false, false, 1000, 0) },
        .{ .name = "snan_payload_5", .bits = 0x7E00_0000_0000_0005, .expected = d.d128_nan_64x64(false, true, 5, 0) },
    };
    for (cases) |tc| {
        const decoded = c.d128_from_dpd64(@bitCast(tc.bits));
        t.expect(d.d128_bitwiseEQ(decoded, tc.expected)) catch |e| {
            std.debug.print("dpd64 decode mismatch for {s}\n", .{tc.name});
            return e;
        };
        try t.expectEqual(d.d128_isNaN(tc.expected), d.d128_isNaN(decoded));
        try t.expectEqual(d.d128_isSignaling(tc.expected), d.d128_isSignaling(decoded));
        try t.expectEqual(d.d128_isInfinite(tc.expected), d.d128_isInfinite(decoded));
        try t.expectEqual(d.d128_isZero(tc.expected), d.d128_isZero(decoded));
        try t.expectEqual(d.d128_signFlag(tc.expected), d.d128_signFlag(decoded));
        if (d.d128_isFiniteNonzero(tc.expected)) try t.expectEqual(d.d128_qExp(tc.expected), d.d128_qExp(decoded));
        if (d.d128_isNaN(tc.expected)) try t.expectEqual(d.d128_nanPayload(tc.expected).v, d.d128_nanPayload(decoded).v);
    }
}

// Parser round-trip: the `#` + 16-hex-digit dectest spelling must yield the
// same bits, and malformed input must return null.
test "hexParser" {
    const p = @import("../core/rosetta/case.zig").dpd64ParseDecTestHex;
    try t.expectEqual(@as(?u64, 0x2238_0000_0000_0001), p("#2238000000000001"));
    try t.expectEqual(@as(?u64, 0x7C00_0000_0000_0005), p("#7c00000000000005"));
    try t.expectEqual(@as(?u64, null), p("2238000000000001")); // missing '#'
    try t.expectEqual(@as(?u64, null), p("#22380000000000")); // too short
    try t.expectEqual(@as(?u64, null), p("#2238000000000001A")); // too long
    try t.expectEqual(@as(?u64, null), p("#22380000000000GG")); // non-hex
}
