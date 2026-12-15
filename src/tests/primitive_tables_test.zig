// The shared power tables (PrimitiveLayer.md §4.5, D16/D53), checked through
// the dword read surface every port exposes (the storage layout is per port).

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const pt = @import("../primitive/primitive_tables.zig");

test "pow10_u128_entriesMatch" {
    // Region A: 10^0..10^38.
    var p: i64 = 0;
    while (p <= 38) : (p += 1) {
        try t.expectEqual(s.ten(p), s.big128(pt.pow10_128_dw0(p), pt.pow10_128_dw1(p)));
    }
}

test "pow10_256_entriesMatch" {
    // Region B: 10^39..10^77, indexed by i = p - 39.
    var p: i64 = 39;
    while (p <= 77) : (p += 1) {
        const i = p - 39;
        try t.expectEqual(s.ten(p), s.big256(pt.pow10_256_dw0(i), pt.pow10_256_dw1(i), pt.pow10_256_dw2(i), pt.pow10_256_dw3(i)));
    }
}

test "pow10_320_entriesMatch" {
    // Region C (the U320 powers): 10^78..10^96, indexed by i = p - 78.
    var p: i64 = 78;
    while (p <= 96) : (p += 1) {
        const i = p - 78;
        const v = s.big256(pt.pow10_320_dw0(i), pt.pow10_320_dw1(i), pt.pow10_320_dw2(i), pt.pow10_320_dw3(i)) +
            (s.ubig(pt.pow10_320_dw4(i)) << 256);
        try t.expectEqual(s.ten(p), v);
    }
}

test "pow5_64_entriesMatch" {
    // 5^0..5^13.
    var p: i64 = 0;
    while (p <= 13) : (p += 1) {
        try t.expectEqual(std.math.pow(s.BI, 5, @intCast(p)), s.ubig(pt.pow5_64(p)));
    }
}
