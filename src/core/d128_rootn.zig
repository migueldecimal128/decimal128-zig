// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 9.2 rootn(x, n) = x^(1/n) for integer n != 0. n = 1 is x itself,
//! n = 2 a square root and n = -1 a reciprocal: one correctly rounded operation each. Any
//! other n is computed in multiple precision to as many digits as the rounding needs
//! (multi_precision_elementary.zig, Go's math/decimal method), then rounded once:
//! correctly rounded in every rounding direction. An exact root takes the preferred
//! exponent floor(Q(x) / n). Ported from decimal128-c (core/src/D128Rootn.c).
//!
//! In Zig: n is i64 and every value of it is valid (the multiple-precision path takes |n|
//! as u64).

const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const divmod = @import("d128_arith_div.zig");
const sqrtmod = @import("d128_sqrt.zig");
const mpe = @import("multi_precision_elementary.zig");
const verify = @import("../verify.zig").verify;
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

const D128_ROOTN_ONE = d.d128_fromInt64(1);

pub fn d128_rootn_tte(x: D128, n: i64) D128 {
    return d128_rootn_rnd_ctxnull(x, n, Round.ROUND_TIES_TO_EVEN, null);
}

pub fn d128_rootn_rnd(x: D128, n: i64, rnd: Round) D128 {
    return d128_rootn_rnd_ctxnull(x, n, rnd, null);
}

pub fn d128_rootn_ctx(x: D128, n: i64, ctx: *Context) D128 {
    return d128_rootn_rnd_ctxnull(x, n, ctx.round, ctx);
}

/// IEEE 754-2019 Section 9.2 rootn(x, n) = x^(1/n) for integer n != 0: correctly rounded
/// in every rounding direction.
pub fn d128_rootn_rnd_ctxnull(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_rootn_rnd_ctxnull(x, n, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (n == 0) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .ROOTN_BAD_ARGS, d.D128_QNAN0);
    }
    const xSign = d.d128_signFlag(x);
    const nIsOdd = (n & 1) != 0;

    if (d.d128_isFinite(x)) {
        if (d.d128_isZero(x)) {
            // rootn(+-0, n): n < 0 -> +-inf (divideByZero); n > 0 -> +-0. Sign carries only
            // for odd n.
            const resultSign = nIsOdd and xSign;
            if (n < 0) {
                return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, resultSign);
            }
            return d.d128_zero(resultSign, 0);
        }
        if (xSign and !nIsOdd) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .ROOTN_BAD_ARGS, d.D128_QNAN0); // even root of negative
        }
        return rootnFNZ(x, n, rounding, ctxnull);
    }
    if (d.d128_isNaN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isInfinite(x), "");
    if (xSign and nIsOdd) {
        return if (n < 0) d.d128_zero(true, 0) else d.D128_NEG_INFINITY; // -inf, odd n
    }
    if (xSign) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .ROOTN_BAD_ARGS, d.D128_QNAN0); // -inf, even n
    }
    return if (n < 0) d.d128_zero(false, 0) else d.D128_POS_INFINITY; // +inf
}

fn rootnFNZ(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    switch (n) {
        1 => return x,
        2 => return sqrtmod.d128_sqrt_rnd_ctxnull(x, rounding, ctxnull),
        -1 => return divmod.d128_divide_rnd_ctxnull(D128_ROOTN_ONE, x, rounding, ctxnull),
        else => {},
    }
    return mpe.roundUnroundedResult_ctxnull(mpe.multiPrecisionRootn128(mpe.unpackedFromD128(x), n), rounding, ctxnull);
}
