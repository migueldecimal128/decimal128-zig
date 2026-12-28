// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Exercises the public wrapper surface end-to-end, through the public types
// only — the API a real consumer sees, sitting on top of the validated core.

const std = @import("std");
const t = std.testing;
const w = @import("../wrapper/decimal128.zig");
const Decimal128 = w.Decimal128;
const DecimalContext = w.DecimalContext;
const DecimalFlags = w.DecimalFlags;
const DecimalComparison = w.DecimalComparison;
const DecimalClass = w.DecimalClass;
const Rounding = w.Rounding;

fn d(n: i64) Decimal128 {
    return Decimal128.fromInt(n);
}

fn p(text: []const u8) Decimal128 {
    return Decimal128.parse(text).?;
}

fn str(x: Decimal128, buf: []u8) []const u8 {
    return x.string(.automatic, buf);
}

test "constructFromInt" {
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("42", str(d(42), &buf));
    try t.expectEqualStrings("-7", str(d(-7), &buf));
    try t.expect(d(0).isZero());
    try t.expect(Decimal128.fromUInt(7).isEqual(d(7)));
}

test "parseValidAndInvalid" {
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("3.14", str(Decimal128.parse("3.14").?, &buf));
    try t.expect(Decimal128.parse("-1E+10") != null);
    try t.expect(Decimal128.parse("not a number") == null);
}

test "constructionFromValueAndString" {
    var buf: [64]u8 = undefined;
    try t.expect(d(100).isEqual(Decimal128.fromInt(100)));
    try t.expectEqualStrings("2.5", str(p("2.5"), &buf));
}

test "arithmetic" {
    var buf: [64]u8 = undefined;
    // The headline decimal property: 0.1 + 0.2 is exactly 0.3.
    try t.expectEqualStrings("0.3", str(p("0.1").add(p("0.2")), &buf));
    try t.expect(d(6).multiply(d(7)).isEqual(d(42)));
    try t.expect(d(10).subtract(d(3)).isEqual(d(7)));
    try t.expect(d(1).divide(d(4)).isEqual(p("0.25")));
}

test "accumulation" {
    var acc = d(0);
    acc = acc.add(d(5));
    acc = acc.subtract(d(2));
    acc = acc.multiply(d(4));
    try t.expect(acc.isEqual(d(12)));
}

test "comparingAndSorting" {
    var v = [_]Decimal128{ d(3), d(1), d(2), d(-5), d(10) };
    std.mem.sort(Decimal128, &v, {}, struct {
        fn lt(_: void, a: Decimal128, b: Decimal128) bool {
            return a.isLess(b);
        }
    }.lt);
    const want = [_]i64{ -5, 1, 2, 3, 10 };
    for (v, want) |x, n| try t.expect(x.isEqual(d(n)));
    try t.expect(d(1).isLess(d(2)));
    try t.expect(Decimal128.zero.isEqual(d(0)));
}

test "ieeeEqualitySemantics" {
    // +0 == -0, and NaN != NaN, matching f64.
    try t.expect(d(0).isEqual(d(0).negated()));
    try t.expect(!Decimal128.nan.isEqual(Decimal128.nan));
    try t.expect(!Decimal128.nan.isLess(d(1)));
}

test "signAndMagnitude" {
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("-3", str(d(3).negated(), &buf));
    try t.expect(d(-9).magnitude().isEqual(d(9)));
    try t.expect(d(4).negated().isEqual(d(-4)));
}

test "classification" {
    try t.expect(Decimal128.infinity.isInfinite());
    try t.expect(Decimal128.infinity.negated().isInfinite());
    try t.expect(Decimal128.nan.isNaN());
    try t.expect(Decimal128.signalingNaN.isSignalingNaN());
    try t.expect(d(0).isFinite());
    try t.expect(d(-1).isSignNegative());
    try t.expect(!d(1).isSignNegative());
}

test "roundingModeBridge" {
    var buf: [64]u8 = undefined;
    // Toward-zero keeps the last digit a 3, never rounding the tail up.
    try t.expect(std.mem.endsWith(u8, str(Rounding.towardZero.divide(d(1), d(3)), &buf), "3"));
    try t.expect(std.mem.endsWith(u8, str(Rounding.towardPositive.divide(d(1), d(3)), &buf), "4"));
}

test "formatStyles" {
    var buf: [64]u8 = undefined;
    const v = p("1500");
    try t.expectEqualStrings("1500", v.string(.automatic, &buf));
    try t.expectEqualStrings("1.500E+3", v.string(.exponential, &buf));
    try t.expectEqualStrings("1500E+0", v.string(.coefficientExponent, &buf));
    try t.expectEqualStrings("+1500E+0", v.string(.intelLibbid, &buf));
    try t.expectEqualStrings("-50E-3", p("-0.050").string(.intelLibbid, &buf));
    try t.expectEqualStrings("-Inf", p("-Infinity").string(.intelLibbid, &buf));
    try t.expectEqualStrings("+NaN", p("NaN12").string(.intelLibbid, &buf));
    try t.expectEqualStrings("-SNaN", p("-sNaN").string(.intelLibbid, &buf));
    // Engineering keeps a value within plain range as-is (it only forces an
    // exponent — a multiple of 3 — once out of plain range).
    try t.expectEqualStrings("1500", v.string(.engineering, &buf));
    const x = p("0.00001234");
    try t.expectEqualStrings("1.234E-5", x.string(.exponential, &buf));
    try t.expectEqualStrings("0.00001234", str(x, &buf));
}

test "decimalFlagsBitLayout" {
    // Raw bit positions are load-bearing: they must equal the core's
    // Exception754 ordering so a snapshot crosses as a bare integer.
    try t.expectEqual(@as(i64, 1 << 0), DecimalFlags.invalidOperation.rawValue);
    try t.expectEqual(@as(i64, 1 << 1), DecimalFlags.divisionByZero.rawValue);
    try t.expectEqual(@as(i64, 1 << 2), DecimalFlags.overflow.rawValue);
    try t.expectEqual(@as(i64, 1 << 3), DecimalFlags.underflow.rawValue);
    try t.expectEqual(@as(i64, 1 << 4), DecimalFlags.inexact.rawValue);
}

test "decimalFlagsSetAlgebra" {
    var f = DecimalFlags.inexact.unionWith(DecimalFlags.overflow);
    try t.expect(f.contains(DecimalFlags.overflow));
    try t.expect(!f.contains(DecimalFlags.underflow));
    try t.expectEqual(@as(i64, (1 << 4) | (1 << 2)), f.rawValue);
    try t.expect(f.subtracting(DecimalFlags.overflow).eql(DecimalFlags.inexact));
    f = f.unionWith(DecimalFlags.underflow);
    try t.expect(f.contains(DecimalFlags.underflow));
    // Round-trips through the raw word the core boundary hands back.
    try t.expect((DecimalFlags{ .rawValue = f.rawValue }).eql(f));
    try t.expect(DecimalFlags.none.isEmpty());
}

test "contextAccumulatesAndClearsFlags" {
    var ctx = DecimalContext.ieee754();
    try t.expect(ctx.raisedFlags().isEmpty());
    // 1/3 is inexact.
    _ = ctx.divide(d(1), d(3));
    try t.expect(ctx.raisedFlags().contains(DecimalFlags.inexact));
    ctx.clearFlags();
    try t.expect(ctx.raisedFlags().isEmpty());
    // An exact operation raises nothing.
    _ = ctx.add(d(2), d(2));
    try t.expect(ctx.raisedFlags().isEmpty());
}

test "contextSignalsDivisionByZero" {
    var ctx = DecimalContext.ieee754();
    try t.expect(ctx.divide(d(1), d(0)).isInfinite());
    try t.expect(ctx.raisedFlags().contains(DecimalFlags.divisionByZero));
}

test "contextRoundingDirects" {
    var buf: [64]u8 = undefined;
    // Same operation, two directions, through a context.
    var down = DecimalContext.init(.towardZero);
    var up = DecimalContext.init(.towardPositive);
    try t.expect(std.mem.endsWith(u8, str(down.divide(d(2), d(3)), &buf), "6")); // 0.666…6 truncated
    try t.expect(std.mem.endsWith(u8, str(up.divide(d(2), d(3)), &buf), "7")); // rounded up
    try t.expect(down.raisedFlags().contains(DecimalFlags.inexact));
    var ctx = DecimalContext.ieee754();
    ctx.setRounding(.towardZero);
    try t.expectEqual(Rounding.towardZero, ctx.rounding);
}

// MARK: - Broadened op coverage

test "squareRootAndFma" {
    try t.expect(d(144).squareRoot().isEqual(d(12)));
    try t.expect(d(9).squareRoot().isEqual(d(3)));
    // 1 + 2*3 with a single rounding.
    try t.expect(d(1).addingProduct(d(2), d(3)).isEqual(d(7)));
    var ctx = DecimalContext.ieee754();
    _ = ctx.squareRoot(d(2)); // √2 is inexact
    try t.expect(ctx.raisedFlags().contains(DecimalFlags.inexact));
}

test "transcendentals" {
    try t.expect(d(0).exp().isEqual(d(1))); // e^0 = 1
    try t.expect(d(2).exp10().isEqual(d(100))); // 10^2 = 100
    try t.expect(d(1).log().isEqual(d(0))); // ln 1 = 0
    try t.expect(p("1000").log10().isEqual(d(3))); // log10 1000 = 3
}

test "remainders" {
    // Truncating: quotient toward zero (5/3 -> 1, rem 2).
    try t.expect(d(5).remainderTrunc(d(3)).isEqual(d(2)));
    // IEEE nearest: quotient to nearest even (5/3 -> 2, rem -1).
    try t.expect(d(5).remainderNear(d(3)).isEqual(d(-1)));
}

test "roundToIntegral" {
    try t.expect(p("2.5").rounded().isEqual(d(2))); // ties to even
    try t.expect(p("3.5").rounded().isEqual(d(4))); // ties to even
    try t.expect(Rounding.towardZero.roundToIntegral(p("2.5")).isEqual(d(2)));
    try t.expect(Rounding.towardPositive.roundToIntegral(p("2.5")).isEqual(d(3)));
    var ctx = DecimalContext.ieee754();
    _ = ctx.roundToIntegral(p("2.5"));
    try t.expect(ctx.raisedFlags().contains(DecimalFlags.inexact));
}

test "adjacentValues" {
    try t.expect(d(1).nextUp().comparePartial(d(1)) == .descending);
    try t.expect(d(1).nextDown().isLess(d(1)));
}

test "scaleAndQuantum" {
    var buf: [64]u8 = undefined;
    try t.expect(d(5).scaled(2).isEqual(d(500)));
    const v = p("2.5");
    try t.expectEqualStrings("2.5", str(v.quantized(p("0.1")), &buf));
    try t.expectEqualStrings("2", str(v.quantized(d(1)), &buf)); // to integer, ties to even
    try t.expect(v.hasSameQuantum(p("0.1")));
    try t.expect(!v.hasSameQuantum(d(1)));
}

test "minMax" {
    try t.expect(Decimal128.minimum(d(2), d(5)).isEqual(d(2)));
    try t.expect(Decimal128.maximum(d(2), d(5)).isEqual(d(5)));
    try t.expect(Decimal128.minimumMagnitude(d(-3), d(2)).isEqual(d(2)));
    try t.expect(Decimal128.maximumMagnitude(d(-3), d(2)).isEqual(d(-3)));
    // NaN propagates (IEEE 754-2019 minimum/maximum).
    try t.expect(Decimal128.minimum(Decimal128.nan, d(5)).isNaN());
}

test "finerClassification" {
    try t.expect(d(1).isNormal());
    try t.expect(!d(0).isNormal());
    try t.expect(d(1).isCanonical());
    try t.expect(!d(1).isSubnormal());
    try t.expect(p("1E-6176").isSubnormal());
}

test "totalOrderAndCopySign" {
    try t.expect(d(1).isTotallyOrdered(d(2)));
    try t.expect(!d(2).isTotallyOrdered(d(1)));
    // NaN is greatest in total order.
    try t.expect(d(1).isTotallyOrdered(Decimal128.nan));
    try t.expect(Decimal128.fromSignMagnitude(d(-1), d(5)).isEqual(d(-5)));
    try t.expect(Decimal128.fromSignMagnitude(d(1), d(-5)).isEqual(d(5)));
}

test "threeWayCompare" {
    try t.expect(d(1).comparePartial(d(2)) == .ascending);
    try t.expect(d(2).comparePartial(d(2)) == .equal);
    try t.expect(d(3).comparePartial(d(2)) == .descending);
    try t.expect(Decimal128.nan.comparePartial(d(1)) == .unordered);
    // Cohorts compare numerically equal under the IEEE compare.
    try t.expect(p("1.0").comparePartial(p("1.00")) == .equal);
}

test "compareSignalsOnNaN" {
    // Quiet compare: a *quiet* NaN does not signal; a signaling NaN does.
    var q = DecimalContext.ieee754();
    _ = q.comparePartial(Decimal128.nan, d(1));
    try t.expect(q.raisedFlags().isEmpty());
    var s = DecimalContext.ieee754();
    _ = s.comparePartial(Decimal128.signalingNaN, d(1));
    try t.expect(s.raisedFlags().contains(DecimalFlags.invalidOperation));
    // Signaling compare: even a quiet NaN signals.
    var sig = DecimalContext.ieee754();
    try t.expect(sig.comparePartialSignaling(Decimal128.nan, d(1)) == .unordered);
    try t.expect(sig.raisedFlags().contains(DecimalFlags.invalidOperation));
}

test "totalOrderingThreeWay" {
    try t.expect(d(1).totalOrdering(d(2)) == .ascending);
    try t.expect(d(2).totalOrdering(d(2)) == .equal);
    // Distinct cohorts are NOT equal under total order (it never returns
    // .unordered, and it distinguishes 1.0 from 1.00).
    try t.expect(p("1.0").totalOrdering(p("1.00")) != .equal);
    // Magnitude total order ignores sign.
    try t.expect(d(-5).totalMagnitudeOrdering(d(5)) == .equal);
}

test "ieeePredicates" {
    try t.expect(d(1).isEqual(d(1)));
    try t.expect(d(1).isLess(d(2)));
    try t.expect(d(2).isLessThanOrEqual(d(2)));
    try t.expect(Decimal128.nan.isUnordered(d(1)));
    try t.expect(!d(1).isUnordered(d(2)));
    // NaN is unequal and not less-than anything.
    try t.expect(!Decimal128.nan.isEqual(Decimal128.nan));
    try t.expect(!Decimal128.nan.isLess(d(1)));
}

test "integerDivisionAndRemainder" {
    try t.expect(d(7).integerDivided(d(2)).isEqual(d(3)));
    var ctx = DecimalContext.ieee754();
    try t.expect(ctx.remainderNear(d(7), d(0)).isNaN());
    try t.expect(ctx.raisedFlags().contains(DecimalFlags.invalidOperation));
}

test "minMaxNumberIgnoresNaN" {
    // "Number" forms return the number when one operand is NaN…
    try t.expect(Decimal128.maximumNumber(Decimal128.nan, d(5)).isEqual(d(5)));
    try t.expect(Decimal128.minimumNumber(d(2), Decimal128.nan).isEqual(d(2)));
    // …whereas the propagating forms yield NaN.
    try t.expect(Decimal128.maximum(Decimal128.nan, d(5)).isNaN());
}

test "contextParseIEEE" {
    var buf: [64]u8 = undefined;
    // Valid, in-precision: exact, no flags.
    var ctx = DecimalContext.ieee754();
    try t.expectEqualStrings("3.14", str(ctx.parseOrNaN("3.14"), &buf));
    try t.expect(ctx.raisedFlags().isEmpty());
    // Over-precision literal (35 digits) is rounded → inexact.
    var ctx_round = DecimalContext.ieee754();
    try t.expect(ctx_round.parseOrNaN("1.0000000000000000000000000000000005").isFinite());
    try t.expect(ctx_round.raisedFlags().contains(DecimalFlags.inexact));
    // Malformed input → quiet NaN + invalidOperation (never null/trap).
    var ctx_bad = DecimalContext.ieee754();
    try t.expect(ctx_bad.parseOrNaN("not a number").isNaN());
    try t.expect(ctx_bad.raisedFlags().contains(DecimalFlags.invalidOperation));
    // Rounding direction governs the over-precision rounding.
    var up = DecimalContext.init(.towardPositive);
    try t.expect(std.mem.endsWith(u8, str(up.parseOrNaN("1.0000000000000000000000000000000001"), &buf), "1"));
}

test "classAndQuantumExponent" {
    try t.expectEqual(DecimalClass.positiveNormal, d(1).decimalClass());
    try t.expectEqual(DecimalClass.negativeNormal, d(-1).decimalClass());
    try t.expectEqual(DecimalClass.positiveZero, d(0).decimalClass());
    try t.expectEqual(DecimalClass.negativeZero, d(0).negated().decimalClass());
    try t.expectEqual(DecimalClass.positiveInfinity, Decimal128.infinity.decimalClass());
    try t.expectEqual(DecimalClass.quietNaN, Decimal128.nan.decimalClass());
    try t.expectEqual(DecimalClass.signalingNaN, Decimal128.signalingNaN.decimalClass());
    try t.expectEqual(DecimalClass.positiveSubnormal, p("1E-6176").decimalClass());
    // Quantum exponent = the value's decimal (stored) exponent.
    try t.expectEqual(@as(i64, -2), p("1.00").quantumExponent());
    try t.expectEqual(@as(i64, 5), p("1E5").quantumExponent());
    // NaN is an invalid quantum query.
    var ctx = DecimalContext.ieee754();
    _ = ctx.quantumExponent(Decimal128.nan);
    try t.expect(ctx.raisedFlags().contains(DecimalFlags.invalidOperation));
}

test "toInt64Conversions" {
    const three_seven = p("3.7");
    const two_five = p("2.5");
    // (a) Range guard: rounding-independent, range only (not integrality).
    try t.expect(three_seven.fitsInt64());
    try t.expect(three_seven.fitsUInt64());
    try t.expect(three_seven.negated().fitsInt64());
    try t.expect(!three_seven.negated().fitsUInt64()); // negative nonzero
    try t.expect(!p("1E100").fitsInt64());
    try t.expect(!Decimal128.nan.fitsInt64());
    // (b) Fallible-exact: succeeds only for exact integers in range.
    try t.expectEqual(@as(?i64, 3), d(3).toInt64Exactly());
    try t.expectEqual(@as(?i64, -3), d(-3).toInt64Exactly());
    try t.expectEqual(@as(?u64, 3), d(3).toUInt64Exactly());
    try t.expect(three_seven.toInt64Exactly() == null); // fractional → null
    try t.expect(d(-3).toUInt64Exactly() == null); // negative → null
    try t.expect(p("1E100").toInt64Exactly() == null); // out of range → null
    try t.expect(Decimal128.nan.toInt64Exactly() == null); // NaN → null
    // (c) Directed forms round a fraction (unchanged).
    try t.expectEqual(@as(i64, 4), Rounding.tiesToEven.toInt64(three_seven));
    try t.expectEqual(@as(i64, 2), Rounding.tiesToEven.toInt64(two_five)); // ties to even
    try t.expectEqual(@as(i64, 3), Rounding.towardPositive.toInt64(two_five));
    // signal-inexact variant records a discarded fraction…
    var ctx = DecimalContext.ieee754();
    _ = ctx.toInt64SignalingInexact(three_seven);
    try t.expect(ctx.raisedFlags().contains(DecimalFlags.inexact));
    // …but an exact value raises nothing.
    var ctx_exact = DecimalContext.ieee754();
    _ = ctx_exact.toInt64SignalingInexact(d(5));
    try t.expect(ctx_exact.raisedFlags().isEmpty());
    // Out-of-range is an invalid conversion.
    var ctx_range = DecimalContext.ieee754();
    _ = ctx_range.toInt64(p("1E100"));
    try t.expect(ctx_range.raisedFlags().contains(DecimalFlags.invalidOperation));
}

test "bidDpdInterchange" {
    var raw_buf: [64]u8 = undefined;
    var buf: [64]u8 = undefined;
    // Both encodings round-trip losslessly, preserving value AND cohort.
    for ([_][]const u8{ "3.14", "-1E+10", "0", "-0", "1.00", "Infinity", "-Infinity", "NaN" }) |text| {
        const v = p(text);
        const raw = v.string(.coefficientExponent, &raw_buf);
        try t.expectEqualStrings(raw, Decimal128.fromBid128(v.toBid128()).string(.coefficientExponent, &buf));
        try t.expectEqualStrings(raw, Decimal128.fromDpd128(v.toDpd128()).string(.coefficientExponent, &buf));
    }
    // Cohort survives the round trip (1.00 stays 1.00, not 1).
    try t.expectEqualStrings("1.00", str(Decimal128.fromDpd128(p("1.00").toDpd128()), &buf));
    // The two encodings of the same value decode equal.
    try t.expect(Decimal128.fromBid128(d(42).toBid128()).isEqual(d(42)));
}

test "stripTrailingZerosAndLogB" {
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("1.2", str(p("1.200").strippingTrailingZeros(), &buf));
    try t.expect(p("1000").logB().isEqual(d(3))); // adjusted exponent
    var ctx = DecimalContext.ieee754();
    const r = ctx.logB(d(0));
    try t.expect(r.isInfinite() and r.isSignNegative()); // logB(0) = -∞
    try t.expect(ctx.raisedFlags().contains(DecimalFlags.divisionByZero));
}
