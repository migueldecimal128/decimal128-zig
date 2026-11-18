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

const FIN_ONE = d.d128_fromInt64(1);
const FIN_HALF_CENT = D128{ .ubdLo64 = 5, .ubdHi64 = @bitCast(@as(u64, 0xFFF4_0000_0000_0000)) }; // 0.005

// MARK: - Simple & compound interest

/// Simple interest earned over `periods` periods: principal × rate × periods.
pub fn d128_simpleInterest_tte(principal: D128, rate: D128, periods: D128) D128 {
    return muls.d128_multiply_tte(muls.d128_multiply_tte(principal, rate), periods);
}

/// Future value with compound interest: principal × (1 + rate)^numPeriods.
pub fn d128_compoundInterest_tte(principal: D128, rate: D128, numPeriods: i64) D128 {
    return muls.d128_multiply_tte(principal, compoundm.d128_compound_tte(rate, numPeriods));
}

/// Effective annual rate: (1 + nominalRate / timesPerYear)^timesPerYear − 1.
pub fn d128_effectiveAnnualRate_tte(nominalRate: D128, timesPerYear: i64) D128 {
    const perPeriod = divs.d128_divide_tte(nominalRate, d.d128_fromInt64(timesPerYear));
    return submod.d128_subtract_tte(compoundm.d128_compound_tte(perPeriod, timesPerYear), FIN_ONE);
}

// MARK: - Mortgage / annuity payment

/// Fixed-rate mortgage / annuity payment: PV × r × (1+r)^n / ((1+r)^n − 1).
/// r = 0 → PV / n (interest-free loan).
pub fn d128_mortgagePayment_tte(principal: D128, periodicRate: D128, numPayments: i64) D128 {
    if (d.d128_isZER(periodicRate)) {
        return divs.d128_divide_tte(principal, d.d128_fromInt64(numPayments));
    }
    const factor = compoundm.d128_compound_tte(periodicRate, numPayments); // (1+r)^n
    const num = muls.d128_multiply_tte(muls.d128_multiply_tte(principal, periodicRate), factor);
    const denom = submod.d128_subtract_tte(factor, FIN_ONE);
    return divs.d128_divide_tte(num, denom);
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
    const count: usize = @intCast(@max(0, numPayments));
    const rows = a.alloc(AmortizationRow, count) catch @panic("oom: amortizationSchedule");
    var balance = principal;
    var p: i64 = 1;
    while (p <= numPayments) : (p += 1) {
        const interest = muls.d128_multiply_tte(balance, periodicRate);
        const principalPaid = submod.d128_subtract_tte(payment, interest);
        balance = submod.d128_subtract_tte(balance, principalPaid);
        if ((p == numPayments) and cmp.d128_isLess(nc.d128_abs(balance), FIN_HALF_CENT)) {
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
        return muls.d128_multiply_tte(payment, d.d128_fromInt64(numPeriods));
    }
    const discount = divs.d128_divide_tte(FIN_ONE, compoundm.d128_compound_tte(periodicRate, numPeriods));
    const oneMinus = submod.d128_subtract_tte(FIN_ONE, discount);
    return divs.d128_divide_tte(muls.d128_multiply_tte(payment, oneMinus), periodicRate);
}

/// Future value of an ordinary annuity: PMT × ((1+r)^n − 1) / r. r = 0 → PMT × n.
pub fn d128_futureValueAnnuity_tte(payment: D128, periodicRate: D128, numPeriods: i64) D128 {
    if (d.d128_isZER(periodicRate)) {
        return muls.d128_multiply_tte(payment, d.d128_fromInt64(numPeriods));
    }
    const growth = submod.d128_subtract_tte(compoundm.d128_compound_tte(periodicRate, numPeriods), FIN_ONE);
    return divs.d128_divide_tte(muls.d128_multiply_tte(payment, growth), periodicRate);
}

// MARK: - Single cash-flow helpers

/// Present value of a single future cash flow: FV / (1+r)^n.
pub fn d128_presentValue_tte(futureValue: D128, rate: D128, numPeriods: i64) D128 {
    return divs.d128_divide_tte(futureValue, compoundm.d128_compound_tte(rate, numPeriods));
}

/// Future value of a single present cash flow: PV × (1+r)^n.
pub fn d128_futureValue_tte(presentValue: D128, rate: D128, numPeriods: i64) D128 {
    return muls.d128_multiply_tte(presentValue, compoundm.d128_compound_tte(rate, numPeriods));
}

/// Compound annual growth rate: (FV/PV)^(1/n) − 1. PV and FV must be positive.
pub fn d128_cagr_tte(presentValue: D128, futureValue: D128, numPeriods: i64) D128 {
    verify(cmp.d128_isGreater(presentValue, D128_ZERO), "cagr: presentValue must be positive");
    verify(cmp.d128_isGreater(futureValue, D128_ZERO), "cagr: futureValue must be positive");
    const ratio = divs.d128_divide_tte(futureValue, presentValue);
    return submod.d128_subtract_tte(rootnm.d128_rootn_tte(ratio, numPeriods), FIN_ONE);
}

// MARK: - NPV / IRR / MIRR

/// Net present value of `cashFlows` discounted at `rate`. `cashFlows[0]` is the
/// immediate (t = 0, undiscounted) flow. NPV = Σ CF_t / (1+rate)^t.
pub fn d128_npv_tte(rate: D128, cashFlows: []const D128) D128 {
    var result = D128_ZERO;
    var t: i64 = 0;
    while (@as(usize, @intCast(t)) < cashFlows.len) : (t += 1) {
        const factor = compoundm.d128_compound_tte(rate, t); // (1+rate)^t
        result = addmod.d128_add_tte(result, divs.d128_divide_tte(cashFlows[@intCast(t)], factor));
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
        var divisor = FIN_ONE;
        const onePlusR = addmod.d128_add_tte(FIN_ONE, rate);
        var t: i64 = 0;
        while (@as(usize, @intCast(t)) < cashFlows.len) : (t += 1) {
            const cf = cashFlows[@intCast(t)];
            npvVal = addmod.d128_add_tte(npvVal, divs.d128_divide_tte(cf, divisor));
            if (t > 0) {
                // derivative term: −t · CF_t / (divisor · (1+r))
                const cfT = muls.d128_multiply_tte(cf, d.d128_fromInt64(t));
                const denom = muls.d128_multiply_tte(divisor, onePlusR);
                npvDeriv = submod.d128_subtract_tte(npvDeriv, divs.d128_divide_tte(cfT, denom));
            }
            divisor = muls.d128_multiply_tte(divisor, onePlusR);
        }
        if (d.d128_isZER(npvDeriv)) {
            return D128_QNAN0;
        }
        const step = divs.d128_divide_tte(npvVal, npvDeriv);
        rate = submod.d128_subtract_tte(rate, step);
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
            pvNeg = addmod.d128_add_tte(pvNeg, divs.d128_divide_tte(cf, compoundm.d128_compound_tte(financeRate, t)));
        } else if (cmp.d128_isGreater(cf, D128_ZERO)) {
            fvPos = addmod.d128_add_tte(fvPos, muls.d128_multiply_tte(cf, compoundm.d128_compound_tte(reinvestRate, n - 1 - t)));
        }
    }
    verify(!d.d128_isZER(pvNeg), "mirr: no negative cash flows found");
    const ratio = divs.d128_divide_tte(fvPos, nc.d128_negate(pvNeg));
    return submod.d128_subtract_tte(rootnm.d128_rootn_tte(ratio, n - 1), FIN_ONE);
}
