// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const U256 = @import("../primitive/u256.zig").U256;

const tcs = [_][]const u8{
    "0",
    "1",
    "9",
    "1234",
    "1_234_567",
    "1234567890123456789", // 19 digits, single chunk
    "12345678901234567890", // 20 digits, one mid-flush
    "1234567890123456789012345678901234567890", // 40 digits
    "9" ** 76, // 76 nines
    "9" ** 77, // 77 nines
    "1" ++ "0" ** 76, // 10^76, 77 digits
    // a 78-digit value does not fit, so it is not listed
};

test "testOne" {
    const str = "1234";
    var buf: [80]u8 = undefined;
    try t.expectEqualStrings(str, U256.from(str).description(&buf));
}

// Every table case round-trips; from() drops underscores and leading zeros,
// the rendering emits neither.
test "roundTripAllCases" {
    for (tcs) |str| {
        var want_buf: [80]u8 = undefined;
        var n: usize = 0;
        for (str) |ch| {
            if (ch == '_') continue;
            if (n == 0 and ch == '0') continue;
            want_buf[n] = ch;
            n += 1;
        }
        const want: []const u8 = if (n == 0) "0" else want_buf[0..n];
        var buf: [80]u8 = undefined;
        try t.expectEqualStrings(want, U256.from(str).description(&buf));
    }
}
