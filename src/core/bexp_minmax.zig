//! Conservative lower/upper bounds on the binary exponent of a finite decimal
//! value x = coeff·10^qExp. Used by the magnitude compare to bracket two values
//! by binary exponent before an exact alignment. log2(10) is a fixed-point
//! constant at 2^32; the qExp·LOG2_10 product exceeds 2^31, so intermediates are
//! i64. Branch-free.

const std = @import("std");

// LOG2_10_FLOOR/2^32 <= log2(10) <= CEIL/2^32.
const LOG2_10_FLOOR: i64 = 14267572564;
const LOG2_10_CEIL: i64 = 14267572565;

/// Lower bound: bExpMin <= floor(log2(|x|)).
pub fn calcBExpMin(bitLen: i64, qExp: i64) i64 {
    const bitLenNonZeroMask = (0 - bitLen) >> 63; // 0 if bitLen==0 else -1
    const bitLenLess1 = bitLen - 1;

    // Arithmetic right shift floors; q >= 0 uses FLOOR, q < 0 uses CEIL.
    const scaledFloor = (qExp * LOG2_10_FLOOR) >> 32;
    const scaledCeil = (qExp * LOG2_10_CEIL) >> 32;

    const bExpMinWhenPos = (bitLenLess1 + scaledFloor) & bitLenNonZeroMask;
    const bExpMinWhenNeg = (bitLenLess1 + scaledCeil) & bitLenNonZeroMask;

    const signMask = qExp >> 63;
    return (bExpMinWhenNeg & signMask) | (bExpMinWhenPos & ~signMask);
}

/// Upper bound: bExpMax >= floor(log2(|x|)).
pub fn calcBExpMax(bitLen: i64, qExp: i64) i64 {
    const bitLenNonZeroMask = (0 - bitLen) >> 63;

    // ceil(x) = -floor(-x): negate the constants before the shift, subtract after.
    const scaledNegCeil = (qExp * (0 - LOG2_10_CEIL)) >> 32;
    const scaledNegFloor = (qExp * (0 - LOG2_10_FLOOR)) >> 32;

    const bExpMaxWhenPos = (bitLen - scaledNegCeil - 1) & bitLenNonZeroMask;
    const bExpMaxWhenNeg = (bitLen - scaledNegFloor - 1) & bitLenNonZeroMask;

    const signMask = qExp >> 63;
    return (bExpMaxWhenNeg & signMask) | (bExpMaxWhenPos & ~signMask);
}

test "bexp bounds bracket the true binary exponent" {
    // For x = 1000 (coeff 1, qExp 3, bitLen 1): value 10^3 = 1000, log2 ~= 9.97.
    const lo = calcBExpMin(1, 3);
    const hi = calcBExpMax(1, 3);
    try std.testing.expect(lo <= 9 and hi >= 9);
    // bitLen 0 → both bounds 0.
    try std.testing.expectEqual(@as(i64, 0), calcBExpMin(0, 5));
    try std.testing.expectEqual(@as(i64, 0), calcBExpMax(0, 5));
}
