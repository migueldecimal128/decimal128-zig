// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 §9.2 compound(x, n) = (1+x)^n, Go's math/decimal Compound: the special
//! cases and the exact powers decided from the coefficients, and the rest computed in
//! multiple precision (multi_precision_elementary.zig) and rounded once, so that the
//! results are Go's bit for bit under ties to even. Go rounds only to nearest with ties to
//! even; the other rounding directions round the same 37 digits and sticky bit, which
//! serve any direction. The flags are the port's: an x below -1 (and -inf) is an invalid
//! operation, -1 to a negative power a division by zero, and the rounding signals
//! inexact, overflow and underflow. Ported from decimal128-c (core/src/D128Compound.c).
//!
//! In Zig: n is i64 and every value of it is valid (the multiple-precision path takes |n|
//! as u64).

const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const mpe = @import("multi_precision_elementary.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

pub fn d128_compound_tte(x: D128, n: i64) D128 {
    return d128_compound_rnd_ctxnull(x, n, Round.ROUND_TIES_TO_EVEN, null);
}

pub fn d128_compound_rnd(x: D128, n: i64, rnd: Round) D128 {
    return d128_compound_rnd_ctxnull(x, n, rnd, null);
}

pub fn d128_compound_ctx(x: D128, n: i64, ctx: *Context) D128 {
    return d128_compound_rnd_ctxnull(x, n, ctx.round, ctx);
}

/// IEEE 754-2019 Section 9.2 compound(x, n) = (1 + x)^n for x >= -1 and integer n:
/// correctly rounded in every rounding direction.
pub fn d128_compound_rnd_ctxnull(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_compound_rnd_ctxnull(x, n, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isNaN(x)) {
        // compound(x, 0) is 1 for a quiet NaN (IEEE 754-2019 §9.2).
        if (n == 0 and d.d128_isQuietNaN(x)) {
            return d.d128_fromInt64(1);
        }
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    const dx = mpe.unpackedFromD128(x);
    const r = mpe.multiPrecisionCompound128(dx, n);
    switch (r.value.kind) {
        .nan => return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .COMPOUND_X_LT_NEG_ONE, d.D128_QNAN0),
        .infinity => {
            if (dx.kind == .finite) {
                return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, false); // (1 + -1)^(n<0)
            }
            return d.D128_POS_INFINITY; // (1 + inf)^(n>0)
        },
        // The coefficient has 37 digits when sticky is set, so the rounding drops at least
        // three and the fraction below its last digit only breaks a tie among them.
        .finite => return mpe.roundUnroundedResult_ctxnull(r, rounding, ctxnull),
    }
}
