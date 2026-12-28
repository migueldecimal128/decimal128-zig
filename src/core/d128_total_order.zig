// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754 Section 5.10 totalOrder, and totalOrderMag on |x| and |y|. Ordering (least
//! to greatest):
//!   -qNaN < -sNaN < -Inf < -finite < -0 < +0 < +finite < +Inf < +sNaN < +qNaN
//! Within a finite cohort: for positives, smaller exponent comes first (1.0 < 1.00);
//! for negatives, larger exponent comes first (-1.00 < -1.0). NaNs are ordered by
//! payload (sign-adjusted).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const cmpMagFnzFnz = @import("d128_arith_compare.zig").cmpMagFnzFnz;
const cmp_int_128x128 = @import("../primitive/u128_arith.zig").cmp_int_128x128;
const verify = @import("../verify.zig").verify;

/// Returns `true` iff `x` totalOrders before-or-equal-to `other`.
pub fn d128_isTotallyOrdered(x: D128, other: D128) bool {
    return d128_cmpTotal(x, other) <= 0;
}

/// Returns `true` iff `|x|` totalOrders before-or-equal-to `|other|`.
pub fn d128_isTotallyOrderedMag(x: D128, other: D128) bool {
    return d128_cmpTotalMag(x, other) <= 0;
}

/// Internal: returns negative / 0 / positive, like memcmp.
pub fn d128_cmpTotal(x: D128, y: D128) i64 {
    const xSignMask = d.d128_signMask(x); // 0 or −1
    const ySignMask = d.d128_signMask(y);
    if (xSignMask != ySignMask) {
        // x negative, y non-negative -> x first (-1)
        // x non-negative, y negative -> y first (+1)
        return (xSignMask << 1) + 1;
    }
    const cmpMag = d128_cmpTotalMag(x, y);
    return negateForSign(cmpMag, xSignMask);
}

pub fn d128_cmpTotalMag(x: D128, y: D128) i64 {
    const xNaN = d.d128_isNaN(x);
    const yNaN = d.d128_isNaN(y);
    if (!xNaN and !yNaN) {
        return cmpTotalMagNotNaN(x, y);
    }
    return cmpTotalMagNaN(x, y, xNaN, yNaN);
}

fn cmpTotalMagNotNaN(x: D128, y: D128) i64 {
    if (d.d128_isFiniteNonzero(x) and d.d128_isFiniteNonzero(y)) {
        return cmpTotalMagFnzFnz(x, y);
    }
    if (d.d128_isInfinite(x)) {
        return if (d.d128_isInfinite(y)) 0 else 1;
    }
    if (d.d128_isInfinite(y)) {
        return -1;
    }
    if (d.d128_isFiniteNonzero(x)) {
        return 1; // FNZ > ZER in magnitude
    }
    if (d.d128_isFiniteNonzero(y)) {
        return -1;
    }
    verify(d.d128_isZero(x) and d.d128_isZero(y), "");
    return cmpInt(d.d128_qExp(x), d.d128_qExp(y));
}

fn cmpTotalMagFnzFnz(x: D128, y: D128) i64 {
    const cmpMag = cmpMagFnzFnz(x, y);
    const cmpExp = cmpInt(d.d128_qExp(x), d.d128_qExp(y));
    // Equal magnitudes (same cohort) tie-break on exponent. mask = −1 iff cmpMag==0.
    const mask = ~(cmpMag | -cmpMag) >> 63;
    return cmpMag | (cmpExp & mask);
}

fn cmpTotalMagNaN(x: D128, y: D128, xNaN: bool, yNaN: bool) i64 {
    verify(xNaN or yNaN, "");
    if (!xNaN) {
        return -1; // non-NaN < NaN in magnitude
    }
    if (!yNaN) {
        return 1;
    }
    // Both NaN. sNaN sorts after qNaN in the positive half (larger magnitude).
    const xSNAN = d.d128_isSignaling(x);
    const ySNAN = d.d128_isSignaling(y);
    if (xSNAN != ySNAN) {
        return if (xSNAN) -1 else 1;
    }
    const xPayload = d.d128_nanPayload(x);
    const yPayload = d.d128_nanPayload(y);
    return cmp_int_128x128(xPayload.dw0(), xPayload.dw1(), yPayload.dw0(), yPayload.dw1());
}

inline fn cmpInt(a: i64, b: i64) i64 {
    if (a < b) {
        return -1;
    }
    if (a > b) {
        return 1;
    }
    return 0;
}

// (cmp ^ signMask) - signMask: cmp when signMask == 0, -cmp when signMask ==
// -1.
inline fn negateForSign(cmp: i64, signMask: i64) i64 {
    return (cmp ^ signMask) -% signMask;
}
// MARK: - Tests

// compareTotal cohort/zero/infinity/NaN ranking, reflexivity, and the derived
// isTotallyOrdered predicate are reconciled by the shared Rosetta corpus (dectest
// dqCompareTotal / dqCompareTotalMag + native totalorder). No standalone tuples
// here.
