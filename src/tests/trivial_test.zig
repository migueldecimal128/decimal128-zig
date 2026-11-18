const std = @import("std");
const t = std.testing;
const txt = @import("../primitive/u256_text.zig");
const U256 = @import("../primitive/u256.zig").U256;

test "testTrivialPasses" {
    const zero1 = U256.zero();
    const zero2 = U256.zero();
    try t.expectEqual(zero1.v, zero2.v);
}

test "testOne" {
    const str = "1234";
    var buf: [80]u8 = undefined;
    try t.expectEqualStrings(str, txt.u256_to_decimal(txt.u256_from_decimal(str), &buf));
}
