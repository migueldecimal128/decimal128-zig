//! Public financial functions over `Decimal128` (Finance.md §7), forwarding to
//! the Core `BasicFinance` engine (one byte-identical algorithm per platform).
//! All compute at ties-to-even, quiet. `Finance` is an uninstantiable namespace
//! (a fieldless struct of `pub fn`s — the analog of Swift's caseless `enum`).
//!
//! std-gated (D-Z7): the cash-flow / schedule APIs take an allocator — the
//! schedule returns an allocated slice (caller owns it); npv/irr/mirr materialize
//! a temporary `[]D128` of the operands and free it before returning.

const std = @import("std");
const core = @import("core.zig");
const D128 = core.D128;

const dec = @import("decimal128.zig");
const Decimal128 = dec.Decimal128;

/// One row in an amortization schedule.
pub const AmortizationRow = struct {
    period: i64,
    payment: Decimal128,
    interest: Decimal128,
    principalPaid: Decimal128,
    balance: Decimal128,
};

/// Financial calculations built on `Decimal128`. An uninstantiable namespace:
/// every member is an associated function (`Finance.npv(...)`); it has no fields
/// and is never constructed.
pub const Finance = struct {
    /// Simple interest earned over `periods` periods: principal × rate × periods.
    pub fn simpleInterest(principal: Decimal128, rate: Decimal128, periods: Decimal128) Decimal128 {
        return .{ .core = core.d128_simpleInterest_tte(principal.core, rate.core, periods.core) };
    }

    /// Future value with compound interest: principal × (1 + rate)^periods.
    pub fn compoundInterest(principal: Decimal128, rate: Decimal128, numPeriods: i64) Decimal128 {
        return .{ .core = core.d128_compoundInterest_tte(principal.core, rate.core, numPeriods) };
    }

    /// Effective annual rate: (1 + nominalRate / timesPerYear)^timesPerYear − 1.
    pub fn effectiveAnnualRate(nominalRate: Decimal128, timesPerYear: i64) Decimal128 {
        return .{ .core = core.d128_effectiveAnnualRate_tte(nominalRate.core, timesPerYear) };
    }

    /// Fixed-rate mortgage / annuity payment. `periodicRate` = 0 → principal / numPayments.
    pub fn mortgagePayment(principal: Decimal128, periodicRate: Decimal128, numPayments: i64) Decimal128 {
        return .{ .core = core.d128_mortgagePayment_tte(principal.core, periodicRate.core, numPayments) };
    }

    /// Full amortization schedule — one `AmortizationRow` per payment period,
    /// allocated with `a` (the caller owns and frees the returned slice).
    pub fn amortizationSchedule(a: std.mem.Allocator, principal: Decimal128, periodicRate: Decimal128, numPayments: i64) []AmortizationRow {
        const coreRows = core.d128_amortizationSchedule_tte(a, principal.core, periodicRate.core, numPayments);
        defer a.free(coreRows);
        const rows = a.alloc(AmortizationRow, coreRows.len) catch @panic("oom: amortizationSchedule");
        for (coreRows, 0..) |r, i| {
            rows[i] = .{
                .period = r.period,
                .payment = .{ .core = r.payment },
                .interest = .{ .core = r.interest },
                .principalPaid = .{ .core = r.principalPaid },
                .balance = .{ .core = r.balance },
            };
        }
        return rows;
    }

    /// Present value of an ordinary annuity. `periodicRate` = 0 → payment × numPeriods.
    pub fn presentValueAnnuity(payment: Decimal128, periodicRate: Decimal128, numPeriods: i64) Decimal128 {
        return .{ .core = core.d128_presentValueAnnuity_tte(payment.core, periodicRate.core, numPeriods) };
    }

    /// Future value of an ordinary annuity. `periodicRate` = 0 → payment × numPeriods.
    pub fn futureValueAnnuity(payment: Decimal128, periodicRate: Decimal128, numPeriods: i64) Decimal128 {
        return .{ .core = core.d128_futureValueAnnuity_tte(payment.core, periodicRate.core, numPeriods) };
    }

    /// Present value of a single future cash flow: fv / (1+rate)^numPeriods.
    pub fn presentValue(fv: Decimal128, rate: Decimal128, numPeriods: i64) Decimal128 {
        return .{ .core = core.d128_presentValue_tte(fv.core, rate.core, numPeriods) };
    }

    /// Future value of a single present cash flow: pv × (1+rate)^numPeriods.
    pub fn futureValue(pv: Decimal128, rate: Decimal128, numPeriods: i64) Decimal128 {
        return .{ .core = core.d128_futureValue_tte(pv.core, rate.core, numPeriods) };
    }

    /// Compound annual growth rate: (fv/pv)^(1/numPeriods) − 1. Both must be positive.
    pub fn cagr(pv: Decimal128, fv: Decimal128, numPeriods: i64) Decimal128 {
        return .{ .core = core.d128_cagr_tte(pv.core, fv.core, numPeriods) };
    }

    /// Net present value of `cashFlows` discounted at `rate`. `cashFlows[0]` is
    /// the immediate (t = 0, undiscounted) flow. `a` backs a transient copy of
    /// the operands' engine values.
    pub fn npv(a: std.mem.Allocator, rate: Decimal128, cashFlows: []const Decimal128) Decimal128 {
        const cf = cores(a, cashFlows);
        defer a.free(cf);
        return .{ .core = core.d128_npv_tte(rate.core, cf) };
    }

    /// Internal rate of return (Newton-Raphson) — the rate making NPV = 0, or
    /// `null` if it does not converge. Needs ≥ 2 cash flows.
    pub fn irr(a: std.mem.Allocator, cashFlows: []const Decimal128, guess: Decimal128, tolerance: Decimal128, maxIter: i64) ?Decimal128 {
        const cf = cores(a, cashFlows);
        defer a.free(cf);
        const r = Decimal128{ .core = core.d128_irr_tte(cf, guess.core, tolerance.core, maxIter) };
        return if (r.isNaN()) null else r;
    }

    /// `irr` with the conventional defaults (guess 0.1, tolerance 1e-10, 200 iters).
    pub fn irrDefault(a: std.mem.Allocator, cashFlows: []const Decimal128) ?Decimal128 {
        return Finance.irr(a, cashFlows, Decimal128.parseOrNaN("0.1"), Decimal128.parseOrNaN("1e-10"), 200);
    }

    /// Modified IRR — positive flows reinvested at `reinvestRate`, negative flows
    /// discounted at `financeRate`. Needs at least one negative cash flow.
    pub fn mirr(a: std.mem.Allocator, cashFlows: []const Decimal128, financeRate: Decimal128, reinvestRate: Decimal128) Decimal128 {
        const cf = cores(a, cashFlows);
        defer a.free(cf);
        return .{ .core = core.d128_mirr_tte(cf, financeRate.core, reinvestRate.core) };
    }
};

/// Materialize the engine values of a `Decimal128` slice into a fresh `[]D128`.
fn cores(a: std.mem.Allocator, cashFlows: []const Decimal128) []D128 {
    const out = a.alloc(D128, cashFlows.len) catch @panic("oom: finance cash flows");
    for (cashFlows, 0..) |c, i| out[i] = c.core;
    return out;
}

// MARK: - Tests (public-API tolerance checks, Finance.md §8)

const expect = std.testing.expect;

fn parse(s: []const u8) Decimal128 {
    return Decimal128.parseOrNaN(s);
}
fn close(a: Decimal128, b: Decimal128, tol: Decimal128) bool {
    return a.subtract(b).magnitude().isLess(tol);
}

test "public finance forwards to the engine" {
    // simple interest 1000 × 0.05 × 3 = 150.
    try expect(Finance.simpleInterest(parse("1000"), parse("0.05"), parse("3")).isEqual(parse("150.00")));
    // effective annual rate on 12% nominal, monthly ≈ 0.12682503.
    try expect(close(Finance.effectiveAnnualRate(parse("0.12"), 12), parse("0.12682503"), parse("0.00001")));
}

test "public irr / npv round-trip" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const flows = [_]Decimal128{ parse("-1000"), parse("500"), parse("400"), parse("300"), parse("200") };
    const r = Finance.irrDefault(a, &flows) orelse return error.IrrDidNotConverge;
    try expect(close(Finance.npv(a, r, &flows), Decimal128.zero, parse("1e-6")));
}

test "public amortization schedule closes to zero" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const rows = Finance.amortizationSchedule(arena.allocator(), parse("200000"), parse("0.005"), 360);
    try expect(rows.len == 360);
    try expect(rows[359].balance.isZero());
}
