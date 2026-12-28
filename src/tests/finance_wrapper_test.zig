// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Exercises the public `Finance` API (over `Decimal128`). Same checks as the
// core finance test, but through the wrapper, confirming it forwards correctly.

const std = @import("std");
const t = std.testing;
const Decimal128 = @import("../wrapper/decimal128.zig").Decimal128;
const Finance = @import("../wrapper/finance.zig").Finance;

fn p(text: []const u8) Decimal128 {
    return Decimal128.parse(text).?;
}

fn checkTol(label: []const u8, expected: []const u8, actual: Decimal128, tol: []const u8) !void {
    const diff = actual.subtract(p(expected)).magnitude();
    t.expect(diff.isLessThanOrEqual(p(tol))) catch |e| {
        std.debug.print("{s}: expected {s}\n", .{ label, expected });
        return e;
    };
}

fn check(label: []const u8, expected: []const u8, actual: Decimal128) !void {
    try checkTol(label, expected, actual, "1e-15");
}

test "finance" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const flows = [_]Decimal128{ p("-1000"), p("400"), p("500"), p("400") };
    try check("simpleInterest", "150", Finance.simpleInterest(p("1000"), p("0.05"), p("3")));
    try check("compoundInterest", "1628.894626777441406250", Finance.compoundInterest(p("1000"), p("0.05"), 10));
    try check("effectiveAnnualRate", "0.12682503013196972066", Finance.effectiveAnnualRate(p("0.12"), 12));
    try check("mortgagePayment", "1199.10105030550478918292", Finance.mortgagePayment(p("200000"), p("0.005"), 360));
    try check("mortgagePayment zero-rate", "1000", Finance.mortgagePayment(p("12000"), p("0"), 12));
    const sched = Finance.amortizationSchedule(a, p("200000"), p("0.005"), 360);
    try checkTol("amort row1 interest", "1000", sched[0].interest, "1e-10");
    try checkTol("amort final balance", "0", sched[sched.len - 1].balance, "0.01");
    try check("presentValueAnnuity", "10621.6936288139243718", Finance.presentValueAnnuity(p("500"), p("0.01"), 24));
    try check("futureValueAnnuity", "7867.2209929367732338", Finance.futureValueAnnuity(p("200"), p("0.005"), 36));
    try check("npv r=0.10", "77.38542449286250939143", Finance.npv(a, p("0.10"), &flows));
    try check("npv r=0.20", "-87.96296296296296296296", Finance.npv(a, p("0.20"), &flows));
    const irr = Finance.irrDefault(a, &flows) orelse return error.IrrDidNotConverge;
    try check("irr", "0.14332259275356270085", irr);
    try checkTol("npv at irr", "0", Finance.npv(a, irr, &flows), "1e-8");
    try check("mirr", "0.13490286191516542854", Finance.mirr(a, &flows, p("0.10"), p("0.12")));
    try check("presentValue", "680.58319703375316322003", Finance.presentValue(p("1000"), p("0.08"), 5));
    try check("futureValue", "751.8151294956800000", Finance.futureValue(p("500"), p("0.06"), 7));
    try check("cagr", "0.07177346253629316421", Finance.cagr(p("1000"), p("2000"), 10));
}
