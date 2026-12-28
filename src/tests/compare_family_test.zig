// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Exercises the composite quiet predicates on `Decimal128` and the signaling
// predicate family on `DecimalContext` (which raise invalidOperation on any NaN
// operand).

const std = @import("std");
const t = std.testing;
const w = @import("../wrapper/decimal128.zig");
const Decimal128 = w.Decimal128;
const DecimalContext = w.DecimalContext;
const DecimalFlags = w.DecimalFlags;

fn p(text: []const u8) Decimal128 {
    return Decimal128.parse(text).?;
}

test "quietComposites" {
    const two = p("2");
    const three = p("3");
    const nan = Decimal128.nan;
    // isNotGreater == NOT(self > other): true when <= or unordered.
    try t.expect(two.isNotGreater(three));
    try t.expect(!three.isNotGreater(two));
    try t.expect(two.isNotGreater(nan));
    // isNotLess == NOT(self < other): mirror.
    try t.expect(three.isNotLess(two));
    try t.expect(!two.isNotLess(three));
    try t.expect(two.isNotLess(nan));
    // isOrdered: true iff neither operand is NaN.
    try t.expect(two.isOrdered(three));
    try t.expect(!two.isOrdered(nan));
    // isGreaterUnordered: self > other OR unordered.
    try t.expect(three.isGreaterUnordered(two));
    try t.expect(!two.isGreaterUnordered(three));
    try t.expect(two.isGreaterUnordered(nan));
    // isLessUnordered: self < other OR unordered (mirror).
    try t.expect(two.isLessUnordered(three));
    try t.expect(!three.isLessUnordered(two));
    try t.expect(two.isLessUnordered(nan));
}

test "signalingPredicates" {
    const two = p("2");
    const three = p("3");
    var ctx = DecimalContext.init(.tiesToEven);
    // Boolean results agree with the ordering; no NaN, so no flag raised.
    try t.expect(ctx.isGreaterSignaling(three, two));
    try t.expect(!ctx.isGreaterSignaling(two, three));
    try t.expect(ctx.isLessSignaling(two, three));
    try t.expect(ctx.isEqualSignaling(two, p("2.0")));
    try t.expect(ctx.isNotEqualSignaling(two, three));
    try t.expect(ctx.isLessThanOrEqualSignaling(two, p("2.0")));
    try t.expect(ctx.isGreaterThanOrEqualSignaling(three, two));
    try t.expect(ctx.isNotGreaterSignaling(two, three));
    try t.expect(ctx.isNotLessSignaling(three, two));
    try t.expect(ctx.isOrderedSignaling(two, three));
    try t.expect(!ctx.isUnorderedSignaling(two, three));
    try t.expect(!ctx.raisedFlags().contains(DecimalFlags.invalidOperation));
}

test "signalingRaisesOnNaN" {
    const two = p("2");
    const nan = Decimal128.nan;
    var ctx = DecimalContext.init(.tiesToEven);
    try t.expect(!ctx.raisedFlags().contains(DecimalFlags.invalidOperation));
    // Any NaN operand raises invalidOperation into the context.
    _ = ctx.isGreaterSignaling(two, nan);
    try t.expect(ctx.raisedFlags().contains(DecimalFlags.invalidOperation));
    // A fresh context: unordered-signaling also signals on NaN.
    var ctx2 = DecimalContext.init(.tiesToEven);
    _ = ctx2.isUnorderedSignaling(two, nan);
    try t.expect(ctx2.raisedFlags().contains(DecimalFlags.invalidOperation));
    // The unordered composites signal too, and still answer true.
    var ctx3 = DecimalContext.init(.tiesToEven);
    try t.expect(ctx3.isGreaterUnorderedSignaling(two, nan));
    try t.expect(ctx3.isLessUnorderedSignaling(two, nan));
    try t.expect(ctx3.raisedFlags().contains(DecimalFlags.invalidOperation));
}
