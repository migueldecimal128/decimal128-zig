//! Financial functions built on the decimal128 Core ops (Finance.md). Ported from
//! Swift BasicFinance (structural template: Rust `core_/basic_finance.rs`, the
//! value-return arm). They live in Core — not the wrapper — so every platform
//! shares one byte-identical implementation; they are compositions of the IEEE
//! primitives, not IEEE operations, so each exposes a single ties-to-even (`_tte`)
//! form (Finance.md §3). `compound(x, n) = (1+x)^n`; `rootn` is the integer root.
//!
//! std-gated (D-Z7): the schedule allocates its rows; the cash-flow APIs read a
//! caller-provided `[]const D128` slice.

const std = @import("std");

const d = @import("d128.zig");
const D128 = d.D128;
const D128_ZERO = d.D128_ZERO;
const D128_QNAN0 = d.D128_QNAN0;

const addmod = @import("d128_arith_add.zig");
const submod = @import("d128_arith_sub.zig");
const muls = @import("d128_arith_mul.zig");
const divs = @import("d128_arith_div.zig");
const nc = @import("d128_non_computational.zig");
const cmp = @import("d128_arith_compare.zig");
const compoundm = @import("d128_compound.zig");
const rootnm = @import("d128_rootn.zig");
const parsem = @import("d128_parse.zig");
const verifymod = @import("../verify.zig");
const verify = verifymod.verify;
const demand = verifymod.demand;

// Short aliases for the core ops these compositions lean on.
const add = addmod.d128_add_tte;
const sub = submod.d128_subtract_tte;
const mul = muls.d128_multiply_tte;
const div = divs.d128_divide_tte;
const compound = compoundm.d128_compound_tte;
const rootn = rootnm.d128_rootn_tte;

inline fn finOne() D128 {
    return d.d128_fromInt64(1);
}

// MARK: - Simple & compound interest

/// Simple interest earned over `periods` periods: principal × rate × periods.
pub fn d128_simpleInterest_tte(principal: D128, rate: D128, periods: D128) D128 {
    return mul(mul(principal, rate), periods);
}

/// Future value with compound interest: principal × (1 + rate)^numPeriods.
pub fn d128_compoundInterest_tte(principal: D128, rate: D128, numPeriods: i64) D128 {
    return mul(principal, compound(rate, numPeriods));
}

/// Effective annual rate: (1 + nominalRate / timesPerYear)^timesPerYear − 1.
pub fn d128_effectiveAnnualRate_tte(nominalRate: D128, timesPerYear: i64) D128 {
    const perPeriod = div(nominalRate, d.d128_fromInt64(timesPerYear));
    return sub(compound(perPeriod, timesPerYear), finOne());
}

// MARK: - Mortgage / annuity payment

/// Fixed-rate mortgage / annuity payment: PV × r × (1+r)^n / ((1+r)^n − 1).
/// r = 0 → PV / n (interest-free loan).
pub fn d128_mortgagePayment_tte(principal: D128, periodicRate: D128, numPayments: i64) D128 {
    if (d.d128_isZER(periodicRate)) {
        return div(principal, d.d128_fromInt64(numPayments));
    }
    const factor = compound(periodicRate, numPayments); // (1+r)^n
    const num = mul(mul(principal, periodicRate), factor);
    const denom = sub(factor, finOne());
    return div(num, denom);
}

/// One row in an amortization schedule.
pub const AmortizationRow = struct {
    period: i64,
    payment: D128,
    interest: D128,
    principalPaid: D128,
    balance: D128,
};

/// Full amortization schedule — one row per payment period, allocated with `a`
/// (caller owns the returned slice). The final balance is clamped to exactly zero
/// when its magnitude is below half a cent (a fixed-payment rounding artifact).
pub fn d128_amortizationSchedule_tte(a: std.mem.Allocator, principal: D128, periodicRate: D128, numPayments: i64) []AmortizationRow {
    demand(numPayments <= 100_000, "amortizationSchedule: numPayments exceeds 100000");
    const payment = d128_mortgagePayment_tte(principal, periodicRate, numPayments);
    const halfCent = parsem.d128_parseOrNaN("0.005");
    const count: usize = if (numPayments > 0) @intCast(numPayments) else 0;
    const rows = a.alloc(AmortizationRow, count) catch @panic("oom: amortizationSchedule");
    var balance = principal;
    var p: i64 = 1;
    while (p <= numPayments) : (p += 1) {
        const interest = mul(balance, periodicRate);
        const principalPaid = sub(payment, interest);
        balance = sub(balance, principalPaid);
        if ((p == numPayments) and cmp.d128_isLess(nc.d128_abs(balance), halfCent)) {
            balance = D128_ZERO;
        }
        rows[@intCast(p - 1)] = .{
            .period = p,
            .payment = payment,
            .interest = interest,
            .principalPaid = principalPaid,
            .balance = balance,
        };
    }
    return rows;
}

// MARK: - Annuity present / future value

/// Present value of an ordinary annuity: PMT × (1 − (1+r)^−n) / r. r = 0 → PMT × n.
pub fn d128_presentValueAnnuity_tte(payment: D128, periodicRate: D128, numPeriods: i64) D128 {
    if (d.d128_isZER(periodicRate)) {
        return mul(payment, d.d128_fromInt64(numPeriods));
    }
    const discount = div(finOne(), compound(periodicRate, numPeriods));
    const oneMinus = sub(finOne(), discount);
    return div(mul(payment, oneMinus), periodicRate);
}

/// Future value of an ordinary annuity: PMT × ((1+r)^n − 1) / r. r = 0 → PMT × n.
pub fn d128_futureValueAnnuity_tte(payment: D128, periodicRate: D128, numPeriods: i64) D128 {
    if (d.d128_isZER(periodicRate)) {
        return mul(payment, d.d128_fromInt64(numPeriods));
    }
    const growth = sub(compound(periodicRate, numPeriods), finOne());
    return div(mul(payment, growth), periodicRate);
}

// MARK: - Single cash-flow helpers

/// Present value of a single future cash flow: FV / (1+r)^n.
pub fn d128_presentValue_tte(futureValue: D128, rate: D128, numPeriods: i64) D128 {
    return div(futureValue, compound(rate, numPeriods));
}

/// Future value of a single present cash flow: PV × (1+r)^n.
pub fn d128_futureValue_tte(presentValue: D128, rate: D128, numPeriods: i64) D128 {
    return mul(presentValue, compound(rate, numPeriods));
}

/// Compound annual growth rate: (FV/PV)^(1/n) − 1. PV and FV must be positive.
pub fn d128_cagr_tte(presentValue: D128, futureValue: D128, numPeriods: i64) D128 {
    verify(cmp.d128_isGreater(presentValue, D128_ZERO), "cagr: presentValue must be positive");
    verify(cmp.d128_isGreater(futureValue, D128_ZERO), "cagr: futureValue must be positive");
    const ratio = div(futureValue, presentValue);
    return sub(rootn(ratio, numPeriods), finOne());
}

// MARK: - NPV / IRR / MIRR

/// Net present value of `cashFlows` discounted at `rate`. `cashFlows[0]` is the
/// immediate (t = 0, undiscounted) flow. NPV = Σ CF_t / (1+rate)^t.
pub fn d128_npv_tte(rate: D128, cashFlows: []const D128) D128 {
    var result = D128_ZERO;
    var t: i64 = 0;
    while (@as(usize, @intCast(t)) < cashFlows.len) : (t += 1) {
        const factor = compound(rate, t); // (1+rate)^t
        result = add(result, div(cashFlows[@intCast(t)], factor));
    }
    return result;
}

/// Internal rate of return via Newton-Raphson with the analytic derivative.
/// Returns `D128_QNAN0` if the derivative vanishes or it fails to converge within
/// `maxIter`. Needs ≥ 2 cash flows.
pub fn d128_irr_tte(cashFlows: []const D128, guess: D128, tolerance: D128, maxIter: i64) D128 {
    verify(cashFlows.len >= 2, "irr: need at least 2 cash flows");
    var rate = guess;
    var iter: i64 = 0;
    while (iter < maxIter) : (iter += 1) {
        var npvVal = D128_ZERO;
        var npvDeriv = D128_ZERO;
        var divisor = finOne();
        const onePlusR = add(finOne(), rate);
        var t: i64 = 0;
        while (@as(usize, @intCast(t)) < cashFlows.len) : (t += 1) {
            const cf = cashFlows[@intCast(t)];
            npvVal = add(npvVal, div(cf, divisor));
            if (t > 0) {
                // derivative term: −t · CF_t / (divisor · (1+r))
                const cfT = mul(cf, d.d128_fromInt64(t));
                const denom = mul(divisor, onePlusR);
                npvDeriv = sub(npvDeriv, div(cfT, denom));
            }
            divisor = mul(divisor, onePlusR);
        }
        if (d.d128_isZER(npvDeriv)) {
            return D128_QNAN0;
        }
        const step = div(npvVal, npvDeriv);
        rate = sub(rate, step);
        if (cmp.d128_isLess(nc.d128_abs(step), tolerance)) {
            return rate;
        }
    }
    return D128_QNAN0; // did not converge
}

/// Modified IRR: (FV_pos / |PV_neg|)^(1/(n−1)) − 1, with negative flows discounted
/// at `financeRate` and positive flows compounded forward at `reinvestRate`. Needs
/// at least one negative cash flow.
pub fn d128_mirr_tte(cashFlows: []const D128, financeRate: D128, reinvestRate: D128) D128 {
    const n: i64 = @intCast(cashFlows.len);
    var pvNeg = D128_ZERO;
    var fvPos = D128_ZERO;
    var t: i64 = 0;
    while (t < n) : (t += 1) {
        const cf = cashFlows[@intCast(t)];
        if (cmp.d128_isLess(cf, D128_ZERO)) {
            pvNeg = add(pvNeg, div(cf, compound(financeRate, t)));
        } else if (cmp.d128_isGreater(cf, D128_ZERO)) {
            fvPos = add(fvPos, mul(cf, compound(reinvestRate, n - 1 - t)));
        }
    }
    verify(!d.d128_isZER(pvNeg), "mirr: no negative cash flows found");
    const ratio = div(fvPos, nc.d128_negate(pvNeg));
    return sub(rootn(ratio, n - 1), finOne());
}

// MARK: - Tests (tolerance-based, Finance.md §8)

const expect = std.testing.expect;

fn parse(s: []const u8) D128 {
    var v: D128 = undefined;
    _ = parsem.d128_parse(s, &v);
    return v;
}

/// |a − b| < tol.
fn closeEnough(a: D128, b: D128, tol: D128) bool {
    return cmp.d128_isLess(nc.d128_abs(sub(a, b)), tol);
}

test "simple & compound interest" {
    const p = parse("1000");
    // simple: 1000 × 0.05 × 3 = 150.
    try expect(cmp.d128_isEqual(d128_simpleInterest_tte(p, parse("0.05"), parse("3")), parse("150.00")));
    // compound: 1000 × 1.05^3 = 1157.625.
    try expect(closeEnough(d128_compoundInterest_tte(p, parse("0.05"), 3), parse("1157.625"), parse("0.0001")));
}

test "effective annual rate" {
    // (1 + 0.12/12)^12 − 1 ≈ 0.1268250301.
    try expect(closeEnough(d128_effectiveAnnualRate_tte(parse("0.12"), 12), parse("0.12682503"), parse("0.00001")));
}

test "mortgage payment + amortization closes to zero" {
    const principal = parse("200000");
    const rate = parse("0.005"); // 0.5% / month
    const n: i64 = 360;
    const pay = d128_mortgagePayment_tte(principal, rate, n);
    // ~1199.10 for a 200k / 0.5% / 360 loan.
    try expect(closeEnough(pay, parse("1199.10"), parse("0.02")));

    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const rows = d128_amortizationSchedule_tte(arena.allocator(), principal, rate, n);
    try expect(rows.len == 360);
    try expect(rows[0].period == 1);
    // The final balance is clamped to exactly zero.
    try expect(d.d128_isZER(rows[359].balance));
}

test "zero-rate degenerate paths" {
    try expect(cmp.d128_isEqual(d128_mortgagePayment_tte(parse("1200"), D128_ZERO, 12), parse("100")));
    try expect(cmp.d128_isEqual(d128_presentValueAnnuity_tte(parse("100"), D128_ZERO, 12), parse("1200")));
    try expect(cmp.d128_isEqual(d128_futureValueAnnuity_tte(parse("100"), D128_ZERO, 12), parse("1200")));
}

test "cagr round-trips a doubling" {
    // (2000/1000)^(1/10) − 1 ≈ 0.0717734625.
    try expect(closeEnough(d128_cagr_tte(parse("1000"), parse("2000"), 10), parse("0.07177346"), parse("0.00001")));
}

test "npv and irr agree on a project" {
    const flows = [_]D128{ parse("-1000"), parse("500"), parse("400"), parse("300"), parse("200") };
    // A well-known ~24.89% IRR project.
    const irr = d128_irr_tte(&flows, parse("0.1"), parse("1e-10"), 200);
    try expect(!d.d128_isNAN(irr));
    // NPV at the IRR must be ~0 — the definitive correctness check.
    try expect(closeEnough(d128_npv_tte(irr, &flows), D128_ZERO, parse("1e-6")));
    // Sanity band: this project's IRR ≈ 0.1785.
    try expect(cmp.d128_isGreater(irr, parse("0.17")));
    try expect(cmp.d128_isLess(irr, parse("0.19")));
}

test "mirr with a mix of signs" {
    const flows = [_]D128{ parse("-1000"), parse("500"), parse("400"), parse("300"), parse("200") };
    const m = d128_mirr_tte(&flows, parse("0.10"), parse("0.12"));
    try expect(!d.d128_isNAN(m));
    // MIRR sits between the finance and IRR rates, roughly ~0.15.
    try expect(cmp.d128_isGreater(m, parse("0.10")));
    try expect(cmp.d128_isLess(m, parse("0.25")));
}
