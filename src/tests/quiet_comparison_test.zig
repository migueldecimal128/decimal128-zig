// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Exercises the public quiet comparison predicates on `Decimal128` (the named
// IEEE forms).

const std = @import("std");
const t = std.testing;
const Decimal128 = @import("../wrapper/decimal128.zig").Decimal128;

fn p(text: []const u8) Decimal128 {
    return Decimal128.parse(text).?;
}

test "namedQuietPredicates" {
    const two = p("2");
    const three = p("3");
    try t.expect(two.isEqual(p("2.0")));
    try t.expect(two.isNotEqual(three));
    try t.expect(!two.isNotEqual(p("2.0")));
    try t.expect(two.isLess(three));
    try t.expect(two.isLessThanOrEqual(p("2.0")));
    try t.expect(three.isGreater(two));
    try t.expect(!two.isGreater(three));
    try t.expect(!two.isGreater(p("2.0")));
    try t.expect(three.isGreaterThanOrEqual(two));
    try t.expect(two.isGreaterThanOrEqual(p("2.0")));
    try t.expect(!two.isGreaterThanOrEqual(three));
}

test "nanIsUnordered" {
    const two = p("2");
    const nan = Decimal128.nan;
    // NaN is unordered: not-equal is true; ordering predicates are false.
    try t.expect(two.isNotEqual(nan));
    try t.expect(!two.isGreater(nan));
    try t.expect(!two.isGreaterThanOrEqual(nan));
    try t.expect(!nan.isGreater(two));
    try t.expect(two.isUnordered(nan));
}
