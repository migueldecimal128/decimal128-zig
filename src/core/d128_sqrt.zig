// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 5.4.1 squareRoot. The dispatch handles the special classes;
//! the finite non-zero magnitude is computed by sqrtMagnitudeFnz_ctxnull as an exact
//! integer square root in the unsigned-integer domain, which yields a correctly-rounded
//! result for every input. An exact (perfect-square) result is then reduced toward the
//! GDAS ideal exponent floor(Q/2).

const dpw = @import("../primitive/div_pow10_word_reciprocal.zig"); // udiv128_pow10, udiv128by64_pow10
const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const finalize = @import("finalize.zig");
const stripmod = @import("d128_strip_trailing_zeros.zig");
const U128 = @import("../primitive/u128.zig").U128;
const U256 = @import("../primitive/u256.zig").U256;
const arith = @import("../primitive/u128_arith.zig");
const u256DivRem128 = @import("../primitive/u256_div.zig").u256DivRem128;
const u256_sqrt = @import("u256_sqrt.zig");
const verify = @import("../verify.zig").verify;
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

pub fn d128_sqrt_tte(x: D128) D128 {
    return d128_sqrt_rnd_ctxnull(x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_sqrt_rnd(x: D128, rnd: Round) D128 {
    return d128_sqrt_rnd_ctxnull(x, rnd, null);
}
pub fn d128_sqrt_ctx(x: D128, ctx: *Context) D128 {
    return d128_sqrt_rnd_ctxnull(x, ctx.round, ctx);
}

pub fn d128_sqrt_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_sqrt_rnd_ctxnull(x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isFinite(x)) {
        if (d.d128_isZero(x)) {
            // squareRoot(±0) = ±0; exponent is the preferred floor(Q/2).
            return d.d128_zero(d.d128_signFlag(x), d.d128_qExp(x) >> 1);
        }
        if (d.d128_signFlag(x)) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .SQUARE_ROOT_OF_NEG_FINITE_NON_ZERO, d.D128_QNAN0);
        }
        return sqrtMagnitudeFnz_ctxnull(x, rounding, ctxnull);
    }
    if (d.d128_isNaN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isInfinite(x), "");
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .SQUARE_ROOT_OF_NEG_INFINITY, d.D128_QNAN0);
    }
    return d.D128_POS_INFINITY;
}

/// Square root of a positive, finite, non-zero value, correctly rounded.
///
/// The coefficient is scaled to a 75-76 digit integer `R` (parity chosen so
/// `(scaleUp - rQExp)` is even, keeping the exponent halving exact). Its exact
/// integer floor root `s = floor(sqrtR)` then has 38 digits -- 34 for the result
/// plus 4 guard digits -- and the exact remainder `rem = R - s^2` gives the
/// residue for the final round. `R`, `s^2` and the Newton intermediates all
/// stay below U256's 1.157*10^77 ceiling.
fn sqrtMagnitudeFnz_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const f = u256_sqrt.sqrtFloorScaled(d.d128_u128(x), d.d128_qExp(x), d.d128_digitLen(x));
    const result = finalize.finalize_256_ctxnull(false, f.resultQExp, f.s, f.residue, rounding, ctxnull);

    // GDAS ideal exponent floor(Q/2): reduce toward it ONLY for exact results.
    const isExact = (f.residue == residue.RESIDUE_EXACT) and isMultipleOfPow10_4(f.s);
    if (isExact) {
        const maxToStrip = (d.d128_qExp(x) >> 1) - d.d128_qExp(result);
        if (maxToStrip > 0) {
            return stripmod.d128_stripTrailingZeros(result, maxToStrip);
        }
    }
    return result;
}

// True iff `s` is divisible by 10^4. Since `s` is always exactly 38 digits,
// this holds exactly when its root reduces to <=34 significant digits.
fn isMultipleOfPow10_4(s: U256) bool {
    const w = [4]u64{ @bitCast(s.dw0()), @bitCast(s.dw1()), @bitCast(s.dw2()), @bitCast(s.dw3()) };
    var rem: u64 = 0;
    var i: usize = 4;
    while (i > 0) {
        i -= 1;
        rem = dpw.udiv128_pow10(rem, w[i], 4).r;
    }
    return rem == 0;
}
