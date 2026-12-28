// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! exp(x) = e^x, exp2(x) = 2^x and exp10(x) = 10^x. A finite non-zero x is computed in fixed
//! point first (fixed_point_elementary.zig, decimal128-c-libbid's method), which decides nearly
//! every result; the rest are computed in multiple precision to as many digits as the rounding
//! needs (multi_precision_elementary.zig, Go's math/decimal method). Either way the result
//! is rounded once: correctly rounded in every rounding direction. exp10 of an integer is exact;
//! exp2 of an integer n is pown(2, n), exact when 34 digits hold it; any other non-special
//! result is irrational, hence inexact. Ported from decimal128-c (core/src/D128Exp.c).

const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const verify = @import("../verify.zig").verify;
const finalize = @import("finalize.zig");
const fpe = @import("fixed_point_elementary.zig");
const mpe = @import("multi_precision_elementary.zig");
const powm = @import("d128_pow.zig"); // d128_isExactIntegral
const pownm = @import("d128_pown.zig"); // d128_pown_rnd_ctxnull
const toint = @import("d128_to_integral.zig"); // d128_toInt64TowardZero_ctxnull

pub fn d128_exp_tte(x: D128) D128 {
    return d128_exp_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_exp_rnd(x: D128, rnd: Round) D128 {
    return d128_exp_rnd_ctxnull(x, rnd, null);
}
pub fn d128_exp_ctx(x: D128, ctx: *Context) D128 {
    return d128_exp_rnd_ctxnull(x, ctx.round, ctx);
}

/// IEEE 754-2019 Section 9.2 exp(x) = e^x: correctly rounded in every rounding
/// direction.
pub fn d128_exp_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_exp_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    return expDispatch(x, fpe.FIXED_POINT_BASE_E, rounding, ctxnull);
}
pub fn d128_exp2_tte(x: D128) D128 {
    return d128_exp2_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_exp2_rnd(x: D128, rnd: Round) D128 {
    return d128_exp2_rnd_ctxnull(x, rnd, null);
}
pub fn d128_exp2_ctx(x: D128, ctx: *Context) D128 {
    return d128_exp2_rnd_ctxnull(x, ctx.round, ctx);
}

/// IEEE 754-2019 Section 9.2 exp2(x) = 2^x, correctly rounded.
pub fn d128_exp2_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_exp2_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    return expDispatch(x, fpe.FIXED_POINT_BASE_2, rounding, ctxnull);
}
pub fn d128_exp10_tte(x: D128) D128 {
    return d128_exp10_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_exp10_rnd(x: D128, rnd: Round) D128 {
    return d128_exp10_rnd_ctxnull(x, rnd, null);
}
pub fn d128_exp10_ctx(x: D128, ctx: *Context) D128 {
    return d128_exp10_rnd_ctxnull(x, ctx.round, ctx);
}

pub fn d128_exp10_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_exp10_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    return expDispatch(x, fpe.FIXED_POINT_BASE_10, rounding, ctxnull);
}

fn expDispatch(x: D128, base: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFinite(x)) {
        if (d.d128_isZero(x)) {
            return d.d128_fromInt64(1); // exp(±0) = 1 exactly
        }
        // |x| >= 10^6: the result overflows (x > 0) or underflows to 0 (x < 0).
        if (d.d128_sciExp(x) >= 6) {
            return if (d.d128_signFlag(x)) finalize.finalizeUnderflowFullySwamped(false, rounding, ctxnull) else finalize.finalizeOverflow_ctxnull(false, rounding, ctxnull);
        }
        const r = switch (base) {
            fpe.FIXED_POINT_BASE_2 => blk: {
                // 2^n for a whole number n (below 10^6 in size) is pown(2, n): exact when 34
                // digits hold it, with the preferred exponent 0 or as near as they allow.
                if (powm.d128_isExactIntegral(x)) {
                    return pownm.d128_pown_rnd_ctxnull(d.d128_fromInt64(2), toint.d128_toInt64TowardZero_ctxnull(x, null), rounding, ctxnull);
                }
                if (fpe.fixedPointExp2(x, rounding, ctxnull)) |fixed| return fixed;
                break :blk mpe.multiPrecisionExp2_128(mpe.unpackedFromD128(x));
            },
            fpe.FIXED_POINT_BASE_10 => blk: {
                if (fpe.fixedPointExp10(x, rounding, ctxnull)) |fixed| return fixed;
                break :blk mpe.multiPrecisionExp10_128(mpe.unpackedFromD128(x));
            },
            else => blk: {
                if (fpe.fixedPointExp(x, rounding, ctxnull)) |fixed| return fixed;
                break :blk mpe.multiPrecisionExp128(mpe.unpackedFromD128(x));
            },
        };
        return mpe.roundUnroundedResult_ctxnull(r, rounding, ctxnull);
    }
    if (d.d128_isNaN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isInfinite(x), "");
    if (d.d128_signFlag(x)) {
        return d.d128_zero(false, 0); // exp(−inf) = +0
    }
    return d.D128_POS_INFINITY; // exp(+inf) = +inf
}

// MARK: - Tests

const parse = @import("d128_parse.zig");
const print = @import("d128_print.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");
