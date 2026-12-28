// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Ported from the Kotlin-legacy TestFinance. Tolerance-based (the legacy
// compared |actual − expected| ≤ tol); the Core finance ops are byte-identical
// compositions of d128 arithmetic, so the results match the legacy values.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const f = @import("../core/basic_finance.zig");
const D128 = @import("../core/d128.zig").D128;
const d = @import("../core/d128.zig");
const d128_abs = @import("../core/d128_non_computational.zig").d128_abs;
const d128_subtract_tte = @import("../core/d128_arith_sub.zig").d128_subtract_tte;
const d128_isLessEqual = @import("../core/d128_arith_compare.zig").d128_isLessEqual;

fn checkTol(label: []const u8, expected: []const u8, actual: D128, tol: []const u8) !void {
    const diff = d128_abs(d128_subtract_tte(actual, s.dec(expected)));
    t.expect(d128_isLessEqual(diff, s.dec(tol))) catch |e| {
        std.debug.print("{s}: expected {s}\n", .{ label, expected });
        return e;
    };
}

fn check(label: []const u8, expected: []const u8, actual: D128) !void {
    try checkTol(label, expected, actual, "1e-15");
}

test "finance" {
    const flows = [_]D128{ s.dec("-1000"), s.dec("400"), s.dec("500"), s.dec("400") };
    // simple & compound interest
    try check("simpleInterest", "150", f.d128_simpleInterest_tte(s.dec("1000"), s.dec("0.05"), s.dec("3")));
    try check("compoundInterest", "1628.894626777441406250", f.d128_compoundInterest_tte(s.dec("1000"), s.dec("0.05"), 10));
    try check("effectiveAnnualRate", "0.12682503013196972066", f.d128_effectiveAnnualRate_tte(s.dec("0.12"), 12));
    // mortgage payment
    try check("mortgagePayment", "1199.10105030550478918292", f.d128_mortgagePayment_tte(s.dec("200000"), s.dec("0.005"), 360));
    try check("mortgagePayment zero-rate", "1000", f.d128_mortgagePayment_tte(s.dec("12000"), s.dec("0"), 12));
    // amortization schedule
    const sched = f.d128_amortizationSchedule_tte(t.allocator, s.dec("200000"), s.dec("0.005"), 360);
    defer t.allocator.free(sched);
    try checkTol("amort row1 interest", "1000", sched[0].interest, "1e-10");
    try checkTol("amort final balance", "0", sched[sched.len - 1].balance, "0.01");
    // annuity PV / FV
    try check("presentValueAnnuity", "10621.6936288139243718", f.d128_presentValueAnnuity_tte(s.dec("500"), s.dec("0.01"), 24));
    try check("futureValueAnnuity", "7867.2209929367732338", f.d128_futureValueAnnuity_tte(s.dec("200"), s.dec("0.005"), 36));
    // NPV
    try check("npv r=0.10", "77.38542449286250939143", f.d128_npv_tte(s.dec("0.10"), &flows));
    try check("npv r=0.20", "-87.96296296296296296296", f.d128_npv_tte(s.dec("0.20"), &flows));
    // IRR + NPV-at-IRR ≈ 0
    const irr = f.d128_irr_tte(&flows, s.dec("0.1"), s.dec("1e-10"), 200);
    try t.expect(!d.d128_isNaN(irr)); // IRR converged
    try check("irr", "0.14332259275356270085", irr);
    try checkTol("npv at irr", "0", f.d128_npv_tte(irr, &flows), "1e-8");
    // MIRR
    try check("mirr", "0.13490286191516542854", f.d128_mirr_tte(&flows, s.dec("0.10"), s.dec("0.12")));
    // single PV / FV / CAGR
    try check("presentValue", "680.58319703375316322003", f.d128_presentValue_tte(s.dec("1000"), s.dec("0.08"), 5));
    try check("futureValue", "751.8151294956800000", f.d128_futureValue_tte(s.dec("500"), s.dec("0.06"), 7));
    try check("cagr", "0.07177346253629316421", f.d128_cagr_tte(s.dec("1000"), s.dec("2000"), 10));
}
