//! Magnitude comparison over D48. Returns −1/0/+1.
//!
//! One deliberate difference from d38_cmpMag: D38 aligns by multiplying the
//! larger-exponent coefficient up, which needs the exponent gap to fit the wide
//! type. D48 first compares scientific exponents (exact for nonzero values), so
//! any gap is safe; alignment then needs at most 47 extra digits.

const std = @import("std");
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const n320 = @import("../primitive/u320_native.zig");

inline fn cmp320(a: u320, b: u320) i64 {
    if (a < b) return -1;
    if (a > b) return 1;
    return 0;
}

pub fn d48_cmpMag(x: D48, y: D48) i64 {
    const xZero = d48mod.d48_isZero(x);
    const yZero = d48mod.d48_isZero(y);
    if (xZero or yZero) {
        return @as(i64, @intFromBool(!xZero)) - @as(i64, @intFromBool(!yZero));
    }
    const xs = d48mod.d48_sciExp(x);
    const ys = d48mod.d48_sciExp(y);
    if (xs != ys) {
        return if (xs > ys) 1 else -1;
    }
    // Same leading-digit position: |qDelta| = |digitLen difference| <= 47.
    const qDelta = d48mod.d48_qExp(x) - d48mod.d48_qExp(y);
    if (qDelta >= 0) {
        return cmp320(n320.mulPow10_320(d48mod.d48_u320(x), qDelta), d48mod.d48_u320(y));
    }
    return cmp320(d48mod.d48_u320(x), n320.mulPow10_320(d48mod.d48_u320(y), -qDelta));
}

const expectEqual = std.testing.expectEqual;

test "d48_cmpMag aligns exponents" {
    const f = d48mod.d48_fromSignQExp_160;
    try expectEqual(@as(i64, 1), d48_cmpMag(f(false, 2, 5), f(false, 0, 5)));
    try expectEqual(@as(i64, 0), d48_cmpMag(f(false, 0, 12), f(false, -1, 120)));
    try expectEqual(@as(i64, -1), d48_cmpMag(f(true, 0, 3), f(false, 0, 9)));
    // A huge exponent gap must not overflow the alignment.
    try expectEqual(@as(i64, 1), d48_cmpMag(f(false, 100000, 1), f(false, -100000, 7)));
    try expectEqual(@as(i64, -1), d48_cmpMag(d48mod.D48_ZERO, f(false, -100000, 7)));
    try expectEqual(@as(i64, 0), d48_cmpMag(d48mod.D48_ZERO, d48mod.D48_ZERO));
}
