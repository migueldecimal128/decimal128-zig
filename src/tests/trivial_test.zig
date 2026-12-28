// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const U256 = @import("../primitive/u256.zig").U256;

test "testTrivialPasses" {
    const zero1 = U256.zero();
    const zero2 = U256.zero();
    try t.expectEqual(zero1.v, zero2.v);
}

test "testOne" {
    const str = "1234";
    var buf: [80]u8 = undefined;
    try t.expectEqualStrings(str, U256.from(str).description(&buf));
}
