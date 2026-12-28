// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Range predicates d128_fitsInt64 / d128_fitsUInt64 (rounding-independent,
// conservative closed-interval semantics). See d128_to_integral.zig.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const ti = @import("../core/d128_to_integral.zig");

fn fitsI(x: []const u8) bool {
    return ti.d128_fitsInt64(s.dec(x));
}

fn fitsU(x: []const u8) bool {
    return ti.d128_fitsUInt64(s.dec(x));
}

test "fitsInt64_inRange" {
    try t.expect(fitsI("0"));
    try t.expect(fitsI("1"));
    try t.expect(fitsI("-1"));
    try t.expect(fitsI("3.7")); // range only, not integrality
    try t.expect(fitsI("-3.7"));
    try t.expect(fitsI("1E-10")); // tiny nonzero
    try t.expect(fitsI("9223372036854775807")); // i64 max exactly
    try t.expect(fitsI("-9223372036854775808")); // i64 min exactly
}

test "fitsInt64_outOfRange" {
    try t.expect(!fitsI("9223372036854775808")); // i64 max + 1
    try t.expect(!fitsI("-9223372036854775809")); // i64 min - 1
    try t.expect(!fitsI("9223372036854775807.5")); // conservative: real value > max
    try t.expect(!fitsI("18446744073709551615")); // u64 max (> i64 max)
    try t.expect(!fitsI("1E100"));
}

test "fitsInt64_nonFinite" {
    try t.expect(!fitsI("NaN"));
    try t.expect(!fitsI("Infinity"));
    try t.expect(!fitsI("-Infinity"));
}

test "fitsUInt64_inRange" {
    try t.expect(fitsU("0"));
    try t.expect(fitsU("-0")); // negative zero converts to 0
    try t.expect(fitsU("1"));
    try t.expect(fitsU("3.7"));
    try t.expect(fitsU("9223372036854775808")); // > i64 max, fits u64
    try t.expect(fitsU("18446744073709551615")); // u64 max exactly
}

test "fitsUInt64_rejectsNegativeAndOverflow" {
    try t.expect(!fitsU("-1"));
    try t.expect(!fitsU("-0.3")); // negative nonzero, even though trunc -> 0
    try t.expect(!fitsU("18446744073709551616")); // u64 max + 1
    try t.expect(!fitsU("18446744073709551615.5")); // conservative
    try t.expect(!fitsU("NaN"));
    try t.expect(!fitsU("Infinity"));
}
