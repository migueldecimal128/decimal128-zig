// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 9.2 powr(x, y) = x^y as exp(y log(x)): no negative x, and its own
//! special cases (9.2.1); otherwise pow, correctly rounded in every rounding direction, an exact
//! result with the preferred exponent floor(y Q(x)).
//!
//! Ported from decimal128-c (core/src/D128Powr.c and core/include/D128Powr.h): its domain
//! excludes negative x, and its special cases are its own (9.2.1). For a finite x above zero
//! and a finite nonzero y it is pow, whose value and preferred exponent floor(y Q(x)) it
//! shares.

const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const cmpm = @import("d128_arith_compare.zig"); // cmpMagFnzFnz
const powm = @import("d128_pow.zig"); // d128_pow_rnd_ctxnull
const mpe = @import("multi_precision_elementary.zig"); // multiPrecisionPreferredPowerExponent, unpackedFromD128
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

const D128_POWR_ONE = d.d128_fromInt64(1);

fn powrInvalid(ctxnull: ?*Context) D128 {
    return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .POWER_OF_NEG_BASE_NON_INTEGER_EXPONENT, d.D128_QNAN0);
}

pub fn d128_powr_tte(x: D128, y: D128) D128 {
    return d128_powr_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_powr_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_powr_rnd_ctxnull(x, y, rnd, null);
}
pub fn d128_powr_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_powr_rnd_ctxnull(x, y, ctx.round, ctx);
}

pub fn d128_powr_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_powr_rnd_ctxnull(x, y, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    // powr(qNaN, y) and powr(x, qNaN) are qNaN; a signaling NaN signals invalid.
    if (d.d128_isNaN(x) or d.d128_isNaN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    const xZero = d.d128_isZero(x);
    const xInf = d.d128_isInfinite(x);
    if (d.d128_signFlag(x) and !xZero) {
        return powrInvalid(ctxnull); // x < 0, -inf included
    }
    if (d.d128_isZero(y)) {
        // powr(±0, ±0) and powr(+inf, ±0) are invalid; powr(x, ±0) is 1 for finite x > 0.
        return if (xZero or xInf) powrInvalid(ctxnull) else d.d128_fromInt64(1);
    }
    const yNeg = d.d128_signFlag(y);
    const yInf = d.d128_isInfinite(y);
    if (xZero) {
        if (yNeg) {
            // powr(±0, -inf) is +inf; powr(±0, y) for finite y < 0 is +inf, a pole: divideByZero.
            return if (yInf) d.D128_POS_INFINITY else ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, false);
        }
        // powr(±0, y) is +0 for y > 0: exact, with the preferred exponent floor(y Q(x)) for a
        // finite y.
        if (yInf) return d.d128_zero(false, 0);
        const e = mpe.multiPrecisionPreferredPowerExponent(mpe.unpackedFromD128(y), d.d128_qExp(x));
        return d.d128_zero(false, e); // within ±2^24 + 1; d128_zero clamps it to the range
    }
    if (xInf) {
        if (yInf and !yNeg) return d.D128_POS_INFINITY;
        return if (yNeg) d.d128_zero(false, 0) else d.D128_POS_INFINITY;
    }
    // x is finite and above zero.
    if (yInf) {
        const cmp = cmpm.cmpMagFnzFnz(x, D128_POWR_ONE);
        if (cmp == 0) return powrInvalid(ctxnull); // powr(+1, ±inf)
        return if ((cmp < 0) == yNeg) d.D128_POS_INFINITY else d.d128_zero(false, 0);
    }
    return powm.d128_pow_rnd_ctxnull(x, y, rounding, ctxnull);
}
