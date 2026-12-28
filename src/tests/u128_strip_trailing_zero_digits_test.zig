// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const strip_s128sc_128 = @import("../primitive/u128_strip.zig").strip_s128sc_128;
const U128 = @import("../primitive/u128.zig").U128;

const TC = struct {
    name: []const u8,
    c: []const u8, // U128 input as a decimal string
    max_to_strip: i64,
    expected_stripped: []const u8,
    expected_strip_count: i64,
};

const tcs = [_]TC{
    // Move a case to the top to debug it easily.

    // --- no trailing zeros: nothing to strip ------------------------------
    .{ .name = "one_noZeros", .c = "1", .max_to_strip = 10, .expected_stripped = "1", .expected_strip_count = 0 },
    .{ .name = "odd_noZeros", .c = "12345", .max_to_strip = 10, .expected_stripped = "12345", .expected_strip_count = 0 },
    // --- maxToStrip = 0 short-circuit -------------------------------------
    .{ .name = "budgetZero_evenWithZeros", .c = "1000", .max_to_strip = 0, .expected_stripped = "1000", .expected_strip_count = 0 },
    // --- single-digit strips (< chunk boundary) ---------------------------
    .{ .name = "strip1", .c = "10", .max_to_strip = 5, .expected_stripped = "1", .expected_strip_count = 1 },
    .{ .name = "strip3", .c = "123000", .max_to_strip = 5, .expected_stripped = "123", .expected_strip_count = 3 },
    // --- budget limits the strip count below available --------------------
    .{ .name = "budgetCapsBelowAvailable", .c = "1000000", .max_to_strip = 2, .expected_stripped = "10000", .expected_strip_count = 2 },
    // --- exactly chunk-sized strip (14 digits) ----------------------------
    .{ .name = "strip14_exact", .c = "1" ++ "0" ** 14, .max_to_strip = 14, .expected_stripped = "1", .expected_strip_count = 14 },
    // --- more than one chunk: loops twice ---------------------------------
    .{ .name = "strip28_twoFullChunks", .c = "7" ++ "0" ** 28, .max_to_strip = 30, .expected_stripped = "7", .expected_strip_count = 28 },
    // --- rem != 0 path: chunk=14 tried but residue forces tail call -------
    // Trailing zeros = 5, but stripped128's low 64 bits have many factors of 2,
    // so ntzBits >= 14. divRemPow10(14) gives rem != 0 (residue has nonzero digits
    // above the 5 trailing zeros). u64StripTrailingZeroDigits must finish the job.
    .{ .name = "remNonzero_tailStrips5", .c = "12345" ++ "0" ** 5, .max_to_strip = 20, .expected_stripped = "12345", .expected_strip_count = 5 },
    // --- budget exhausted exactly inside a chunk --------------------------
    .{ .name = "budgetExactlyInsideChunk", .c = "1" ++ "0" ** 20, .max_to_strip = 7, .expected_stripped = "1" ++ "0" ** 13, .expected_strip_count = 7 },
    // --- U128-sized values (> u64 max) ------------------------------------
    // 10^20 = 100_000_000_000_000_000_000, well above u64 max (~1.8e19).
    .{ .name = "above_u64_strip20", .c = "1" ++ "0" ** 20, .max_to_strip = 25, .expected_stripped = "1", .expected_strip_count = 20 },
    // 10^38, near the top of U128 range.
    .{ .name = "near_u128_max_strip38", .c = "1" ++ "0" ** 38, .max_to_strip = 38, .expected_stripped = "1", .expected_strip_count = 38 },
    // U128 value with leading nonzero digits and many trailing zeros.
    .{ .name = "above_u64_mixed", .c = "987654321" ++ "0" ** 25, .max_to_strip = 30, .expected_stripped = "987654321", .expected_strip_count = 25 },
};

test "testCase" {
    for (tcs) |tc| {
        const c = U128.from(tc.c);
        const r = strip_s128sc_128(c.dw0(), c.dw1(), tc.max_to_strip);
        t.expectEqual(U128.from(tc.expected_stripped).v, s.big128(r.strippedDw0, r.strippedDw1)) catch |e| {
            std.debug.print("stripped mismatch: {s}\n", .{tc.name});
            return e;
        };
        try t.expectEqual(tc.expected_strip_count, r.stripCount);
    }
}

/// Reference strip: trailing zeros removed up to the cap.
fn check(c: s.BI, max_to_strip: i64) !void {
    var v = c;
    var count: i64 = 0;
    while (count < max_to_strip and v != 0 and v % 10 == 0) {
        v /= 10;
        count += 1;
    }
    const r = strip_s128sc_128(s.limb(c, 0), s.limb(c, 1), max_to_strip);
    try t.expectEqual(v, s.big128(r.strippedDw0, r.strippedDw1));
    try t.expectEqual(count, r.stripCount);
}

test "strip_acrossDigitsAndCaps" {
    const leaders = [_]u64{ 1, 7, 123, 99_999, 1_000_000_007 };
    const zeros = [_]i64{ 0, 1, 2, 5, 13, 20, 30, 36 };
    const caps = [_]i64{ 0, 1, 3, 8, 13, 20, 40 };
    for (leaders) |d| {
        for (zeros) |k| {
            const c = @as(s.BI, d) * s.ten(k);
            if (c == 0 or c >= (@as(s.BI, 1) << 128)) continue; // nonzero, fits 128 bits
            for (caps) |cap| try check(c, cap);
        }
    }
}

test "strip_maxMagnitudeNoTrailingZero" {
    // 2^128 - 1 ends in ...455 (no trailing zero): nothing stripped.
    try check((@as(s.BI, 1) << 128) - 1, 40);
}
