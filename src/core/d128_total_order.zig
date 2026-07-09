//! IEEE 754 totalOrder / totalOrderMag: a reflexive total order over all bit
//! patterns (ranks NaNs by kind+payload, orders signed zeros, distinguishes
//! cohorts). Returns −1/0/1.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const cmpMagFnzFnz = @import("d128_arith_compare.zig").cmpMagFnzFnz;
const cmp_int_128x128 = @import("../primitive/u128_arith.zig").cmp_int_128x128;
const verify = @import("../verify.zig").verify;

inline fn cmpInt(a: i64, b: i64) i64 {
    return if (a < b) -1 else if (a > b) 1 else 0;
}

// (cmp ^ signMask) − signMask: cmp when signMask==0, −cmp when signMask==−1.
inline fn negateForSign(cmp: i64, signMask: i64) i64 {
    return if (signMask == 0) cmp else -cmp;
}

fn compareTotalOrderMagFnzFnz(x: D128, y: D128) i64 {
    const cmpMag = cmpMagFnzFnz(x, y);
    const cmpExp = cmpInt(d.d128_qExp(x), d.d128_qExp(y));
    // Equal magnitudes (same cohort) tie-break on exponent. mask = −1 iff cmpMag==0.
    const mask = ~(cmpMag | -cmpMag) >> 63;
    return cmpMag | (cmpExp & mask);
}

fn compareTotalOrderMagNaN(x: D128, y: D128, xNaN: bool, yNaN: bool) i64 {
    verify(xNaN or yNaN, "");
    if (!xNaN) return -1; // non-NaN < NaN in magnitude
    if (!yNaN) return 1;
    // Both NaN. sNaN sorts after qNaN in the positive half (larger magnitude).
    const xSNAN = d.d128_isSNAN(x);
    const ySNAN = d.d128_isSNAN(y);
    if (xSNAN != ySNAN) {
        return if (xSNAN) -1 else 1;
    }
    const xPayload = d.d128_nanPayload(x);
    const yPayload = d.d128_nanPayload(y);
    return cmp_int_128x128(xPayload.dw0(), xPayload.dw1(), yPayload.dw0(), yPayload.dw1());
}

fn totalOrderCompareMagNonNaN(x: D128, y: D128) i64 {
    if (d.d128_isFNZ(x) and d.d128_isFNZ(y)) {
        return compareTotalOrderMagFnzFnz(x, y);
    }
    if (d.d128_isINF(x)) {
        return if (d.d128_isINF(y)) 0 else 1;
    }
    if (d.d128_isINF(y)) {
        return -1;
    }
    if (d.d128_isFNZ(x)) return 1; // FNZ > ZER in magnitude
    if (d.d128_isFNZ(y)) return -1;
    verify(d.d128_isZER(x) and d.d128_isZER(y), "");
    return cmpInt(d.d128_qExp(x), d.d128_qExp(y));
}

pub fn compareTotalOrderMag(x: D128, y: D128) i64 {
    const xNaN = d.d128_isNAN(x);
    const yNaN = d.d128_isNAN(y);
    if (!xNaN and !yNaN) {
        return totalOrderCompareMagNonNaN(x, y);
    }
    return compareTotalOrderMagNaN(x, y, xNaN, yNaN);
}

pub fn compareTotalOrder(x: D128, y: D128) i64 {
    const xSignMask = d.d128_signMask(x); // 0 or −1
    const ySignMask = d.d128_signMask(y);
    if (xSignMask != ySignMask) {
        return if (xSignMask == 0) 1 else -1;
    }
    const cmpMag = compareTotalOrderMag(x, y);
    return negateForSign(cmpMag, xSignMask);
}

pub fn d128_isTotallyOrdered(x: D128, other: D128) bool {
    return compareTotalOrder(x, other) <= 0;
}
pub fn d128_isTotallyOrderedMag(x: D128, other: D128) bool {
    return compareTotalOrderMag(x, other) <= 0;
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "total order ranks cohorts, zeros, NaNs" {
    // 1.0 < 1.00 in total order (finer cohort is larger — same magnitude, smaller exp).
    const a = d.decimalFNZ_64x64(false, -1, 10, 0); // 1.0
    const b = d.decimalFNZ_64x64(false, -2, 100, 0); // 1.00
    try expectEqual(@as(i64, 1), compareTotalOrder(a, b)); // 1.0 has larger exponent → after 1.00
    // -0 < +0.
    try expectEqual(@as(i64, -1), compareTotalOrder(d.d128_zero(true, 0), d.d128_zero(false, 0)));
    // positive half: finite < +Infinity < +sNaN < +qNaN.
    try expect(compareTotalOrder(d.decimalFNZ_64x64(false, 0, 5, 0), d.D128_POS_INFINITY) < 0);
    try expect(compareTotalOrder(d.D128_POS_INFINITY, d.D128_SNAN0) < 0);
    try expect(compareTotalOrder(d.D128_SNAN0, d.D128_QNAN0) < 0);
    // reflexive.
    try expectEqual(@as(i64, 0), compareTotalOrder(a, a));
    try expect(d128_isTotallyOrdered(b, a)); // 1.00 <= 1.0 in total order
}
