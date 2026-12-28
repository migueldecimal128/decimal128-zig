// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
// Decode tests for the decimal64 (BID) decoder `d128_from_bid64`.
//
// decimal64 is a strict subset of decimal128, so decoding a 64-bit word is exact:
// the resulting D128 must be bitwise-equal to the same value built from the Core
// factories. There is no decimal64 encoder (decode-only scope), so each case pairs
// a hand-derived 64-bit pattern with its expected D128 rather than round-tripping.

const d = @import("../core/d128.zig");
const D128 = d.D128;
const c = @import("../core/d128_codec_bid.zig");

const TC = struct { name: []const u8, bits: u64, expected: D128 };

test "decodeAllCases" {
    const cases = [_]TC{
        .{ .name = "one", .bits = 0x31C0_0000_0000_0001, .expected = d.decimalFNZ_64x64(false, 0, 1, 0) },
        .{ .name = "negOne", .bits = 0xB1C0_0000_0000_0001, .expected = d.decimalFNZ_64x64(true, 0, 1, 0) },
        .{ .name = "hundred_q0", .bits = 0x31C0_0000_0000_0064, .expected = d.decimalFNZ_64x64(false, 0, 100, 0) },
        .{ .name = "oneDotZeroZero", .bits = 0x3180_0000_0000_0064, .expected = d.decimalFNZ_64x64(false, -2, 100, 0) },
        .{ .name = "seven", .bits = 0x31C0_0000_0000_0007, .expected = d.decimalFNZ_64x64(false, 0, 7, 0) },
        .{ .name = "caseB_prefix8", .bits = (6940 << 50) | 5, .expected = d.decimalFNZ_64x64(false, 0, (8 << 50) | 5, 0) },
        .{ .name = "caseB_prefix9_noncanonical", .bits = (6941 << 50) | 0, .expected = d.d128_zero(false, 0) },
        .{ .name = "posZero_q0", .bits = 0x31C0_0000_0000_0000, .expected = d.d128_zero(false, 0) },
        .{ .name = "posInfinity", .bits = 0x7800_0000_0000_0000, .expected = d.d128_infinity(false) },
        .{ .name = "negInfinity", .bits = 0xF800_0000_0000_0000, .expected = d.d128_infinity(true) },
        .{ .name = "posQNaN", .bits = 0x7C00_0000_0000_0000, .expected = d.d128_nan_64x64(false, false, 0, 0) },
        .{ .name = "posSNaN", .bits = 0x7E00_0000_0000_0000, .expected = d.d128_nan_64x64(false, true, 0, 0) },
        .{ .name = "negQNaN", .bits = 0xFC00_0000_0000_0000, .expected = d.d128_nan_64x64(true, false, 0, 0) },
        .{ .name = "qnan_payload_12345", .bits = 0x7C00_0000_0000_3039, .expected = d.d128_nan_64x64(false, false, 12345, 0) },
        .{ .name = "snan_payload_12345", .bits = 0x7E00_0000_0000_3039, .expected = d.d128_nan_64x64(false, true, 12345, 0) },
        .{ .name = "qnan_payload_max15", .bits = 0x7C00_0000_0000_0000 | 999_999_999_999_999, .expected = d.d128_nan_64x64(false, false, 999_999_999_999_999, 0) },
        .{ .name = "qnan_payload_noncanonical", .bits = 0x7C00_0000_0000_0000 | 1_000_000_000_000_000, .expected = d.d128_nan_64x64(false, false, 0, 0) },
    };
    for (cases) |tc| {
        const decoded = c.d128_from_bid64(@bitCast(tc.bits));
        t.expect(d.d128_bitwiseEQ(decoded, tc.expected)) catch |e| {
            std.debug.print("bid64 decode mismatch for {s}\n", .{tc.name});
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
