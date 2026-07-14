//! Magnitude comparison over D38 (aligns the smaller-exponent operand up into a
//! U256 and compares). Returns −1/0/+1.

const std = @import("std");
const d38mod = @import("d38.zig");
const D38 = d38mod.D38;
const U256 = @import("../primitive/u256.zig").U256;
const cmp_int_128x128 = @import("../primitive/u128_arith.zig").cmp_int_128x128;
const cmp_int_256x256 = @import("../primitive/u256.zig").cmp_int_256x256;
const mulPow10_256_128 = @import("../primitive/mul_pow10.zig").mulPow10_256_128;

pub fn d38_cmpMag(x: D38, y: D38) i64 {
    const qDelta = d38mod.d38_qExp(x) - d38mod.d38_qExp(y);
    if (qDelta == 0) {
        return cmp_int_128x128(x.coeffLo64, x.coeffHi64, y.coeffLo64, y.coeffHi64);
    }
    var xAligned: U256 = undefined;
    var yAligned: U256 = undefined;
    if (qDelta > 0) {
        xAligned = mulPow10_256_128(x.coeffLo64, x.coeffHi64, qDelta);
        yAligned = U256.new(y.coeffLo64, y.coeffHi64, 0, 0);
    } else {
        xAligned = U256.new(x.coeffLo64, x.coeffHi64, 0, 0);
        yAligned = mulPow10_256_128(y.coeffLo64, y.coeffHi64, -qDelta);
    }
    return cmp_int_256x256(xAligned.dw0(), xAligned.dw1(), xAligned.dw2(), xAligned.dw3(), yAligned.dw0(), yAligned.dw1(), yAligned.dw2(), yAligned.dw3());
}

const expectEqual = std.testing.expectEqual;

test "d38_cmpMag aligns exponents" {
    // 5e2 (=500) vs 5e0 (=5): x greater.
    try expectEqual(@as(i64, 1), d38_cmpMag(d38mod.d38_fromSignQExp_64x64(false, 2, 5, 0), d38mod.d38_fromSignQExp_64x64(false, 0, 5, 0)));
    // 12e0 vs 120e-1 (=12): equal magnitude.
    try expectEqual(@as(i64, 0), d38_cmpMag(d38mod.d38_fromSignQExp_64x64(false, 0, 12, 0), d38mod.d38_fromSignQExp_64x64(false, -1, 120, 0)));
    // magnitude ignores sign.
    try expectEqual(@as(i64, -1), d38_cmpMag(d38mod.d38_fromSignQExp_64x64(true, 0, 3, 0), d38mod.d38_fromSignQExp_64x64(false, 0, 9, 0)));
}
