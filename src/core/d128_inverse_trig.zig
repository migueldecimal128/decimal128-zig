// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 9.2 asin, acos, atan and atan2 in radians, and asinPi, acosPi,
//! atanPi and atan2Pi in half-revolutions, correctly rounded in every rounding direction.
//! Table 9.1's domains (asin, acos, asinPi, acosPi of |x| > 1 are invalid) and 9.2.1's special
//! values; the exact results take the preferred exponent 0 (9.2.2). Only zeros and the
//! half-revolution forms at their rational points are exact: asinPi(+-1) = +-1/2,
//! acosPi(0) = 1/2, acosPi(-1) = 1, acosPi(1) = acos(1) = +0, atanPi(+-1) = +-1/4,
//! atanPi(+-inf) = +-1/2, atan2Pi(y, x) at |y| = |x| (+-1/4, +-3/4), and 9.2.1's constants of
//! atan2Pi. atan2(y, x) and atan2Pi(y, x) take y first.
//!
//! After decimal128-c-libbid 648b420 (src/bid128_trig.c, arc, atan, atan2) for the special
//! values and the tiny arguments, with the half-revolution forms added: the angle of a point,
//! in fixed point (fixed_point_trig.zig) or, when its error bound does not decide the rounding,
//! in the base-2 float kernel (base2_float_kernel.zig). Tiny arguments:
//! asin x = x + x^3/6 + ... is x nudged away from zero, atan x = x - x^3/3 + ... toward it; a
//! tiny y/x makes atan2 a nudge of y/x, of pi or of pi/2.
//!
//! Ported from decimal128-c (core/src/D128InverseTrig.c and core/include/D128InverseTrig.h).
//!
//! In Zig: C's entry-point macros are written out, four entry points for each function.

const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const finalize = @import("finalize.zig"); // finalize_128_ctxnull
const residue = @import("../primitive/residue.zig");
const U128 = @import("../primitive/u128.zig").U128;
const ft = @import("finalize_tte.zig"); // digitLen_u128, p10lo
const fx = @import("fixed_point_exp_log.zig"); // lo64, hi64, product, divPow10_q128r64_128
const mpe = @import("multi_precision_elementary.zig"); // powerOfTen128
const fpe = @import("fixed_point_elementary.zig"); // fixedNudge
const fpt = @import("fixed_point_trig.zig"); // fixedPointAngle, fixedPointArcSinCos, fixedPointArcNearZero
const tt = @import("fixed_point_trig_tables.zig"); // TRIG_DEC_*
const base2_float_kernel = @import("base2_float_kernel.zig"); // base2FloatAngle
const logb = @import("d128_logb_scaleb.zig"); // d128_fromInt64QExp_ctxnull
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

/// v times 10^q, an exact result: 1/4, 1/2, 3/4 or 1 (25, -2; 5, -1; 75, -2; 1, 0).
fn arcExact(neg: bool, v: i64, q: i64, ctxnull: ?*Context) D128 {
    return logb.d128_fromInt64QExp_ctxnull(if (neg) -v else v, q, ctxnull);
}

/// A constant c 10^q given by its first 34 digits and whether the rest is above a half:
/// nudged (by less than a tenth of a unit) by a term too small to cross a half, rounded.
fn arcConstant(neg: bool, c: u128, q: i64, aboveHalf: bool, rounding: Round, ctxnull: ?*Context) D128 {
    if (aboveHalf) return fpe.fixedNudge(neg, c +% 1, q, false, rounding, ctxnull);
    return fpe.fixedNudge(neg, c, q, true, rounding, ctxnull);
}

fn arcHalfPi(neg: bool, rounding: Round, ctxnull: ?*Context) D128 {
    return arcConstant(neg, tt.TRIG_DEC_PI_OVER_2_C, -33, tt.TRIG_DEC_PI_OVER_2_ABOVE_HALF, rounding, ctxnull);
}

fn arcFullPi(neg: bool, rounding: Round, ctxnull: ?*Context) D128 {
    return arcConstant(neg, tt.TRIG_DEC_PI_C, -33, tt.TRIG_DEC_PI_ABOVE_HALF, rounding, ctxnull);
}

const Quotient = struct { z: u128, e: i64, exact: bool };

/// y/x = yc 10^yq / (xc 10^xq) as z 10^e, z of 36 digits (35 if it is 10^35 less 1) and the
/// remainder: exact when the quotient is exact. Long division, digit by digit.
fn arcQuotient(yc: u128, yq: i64, xc: u128, xq: i64) Quotient {
    var digits: [34]u32 = undefined;
    var ny: usize = 0;
    var t = yc;
    while (t != 0) : (ny += 1) {
        const qq = fx.divPow10_q128r64_128(t, 1);
        digits[ny] = @intCast(qq.r);
        t = qq.q;
    }
    var z: u128 = 0;
    var r: u128 = 0;
    const limit = mpe.powerOfTen128(35);
    var e = yq - xq;
    var i: isize = @as(isize, @intCast(ny)) - 1;
    while (true) : (i -= 1) {
        var dg: u32 = 0;
        if (i >= 0) {
            dg = digits[@intCast(i)];
        } else if (!(z < limit)) {
            break;
        } else {
            e -= 1;
        }
        r = (r << 3) +% (r << 1) +% dg; // below 10 xc, under 2^117
        var qd: u32 = 0;
        while (!(r < xc)) {
            r -%= xc;
            qd += 1;
        }
        z = (z << 3) +% (z << 1) +% qd;
    }
    return .{ .z = z, .e = e, .exact = r == 0 };
}

/// z 10^e, a little more (when !exact: z is y/x cut short) or a little less (exact: z less 1
/// and above a half), rounded.
fn arcQuotientRounded(neg: bool, z_in: u128, e: i64, exactQ: bool, rounding: Round, ctxnull: ?*Context) D128 {
    var z = z_in;
    if (exactQ) z -%= 1;
    return finalize.finalize_128_ctxnull(neg, e, U128{ .v = z }, if (exactQ) residue.RESIDUE_GT_HALF else residue.RESIDUE_LT_HALF, rounding, ctxnull);
}

/// The angle of the point ((-1)^left xc 10^xq, yc 10^yq), both nonzero and finite, with the
/// sign neg, in radians or, if pi, in half-revolutions; not an exact result.
fn inverseTrigImpl(pi: bool, neg: bool, left: bool, yc: u128, yq: i64, xc: u128, xq: i64, rounding: Round, ctxnull: ?*Context) D128 {
    const ny = ft.digitLen_u128(fx.lo64(yc), fx.hi64(yc));
    const nx = ft.digitLen_u128(fx.lo64(xc), fx.hi64(xc));
    const delta = (yq + ny) - (xq + nx); // y/x in (10^(delta - 1), 10^(delta + 1))
    if (delta >= 40) { // pi/2 less (or, left, more) x/y, below 10^-39
        if (pi) return fpe.fixedNudge(neg, 5, -1, left, rounding, ctxnull);
        return arcHalfPi(neg, rounding, ctxnull);
    }
    if (delta <= -40) { // y/x below 10^-39
        if (left) { // pi less it
            if (pi) return fpe.fixedNudge(neg, 1, 0, false, rounding, ctxnull);
            return arcFullPi(neg, rounding, ctxnull);
        }
        if (!pi) { // y/x less a relative 10^-78 at most: 36 digits leave it on the same side of each half
            const qt = arcQuotient(yc, yq, xc, xq);
            return arcQuotientRounded(neg, qt.z, qt.e, qt.exact, rounding, ctxnull);
        }
        // (y/x)/pi, its series' second term below 10^-78 of the first: y/x moved to 10^-40, and
        // the power of ten after
        const q = -40 - ny + nx;
        const e10 = (yq - xq) - q;
        if (fpt.fixedPointAngle(true, neg, false, yc, xc, q, e10, rounding, ctxnull)) |r| return r;
        return base2_float_kernel.base2FloatAngle(.ARC_FUNCTION_ATAN2, true, neg, false, yc, yq, xc, xq, rounding, ctxnull);
    }
    if (fpt.fixedPointAngle(pi, neg, left, yc, xc, yq - xq, 0, rounding, ctxnull)) |r| return r;
    if (!pi and !left and (delta <= -3)) {
        if (fpt.fixedPointArcNearZero(false, neg, yc, xc, yq - xq, rounding, ctxnull)) |r| return r;
    }
    if (!pi and !left and (delta <= -19)) {
        // A y/x below 10^-18 that is exact in 36 digits leaves atan(y/x) = y/x (1 - (y/x)^2/3 + ...)
        // too near it for the fixed-point bound; it is y/x nudged down.
        const qt = arcQuotient(yc, yq, xc, xq);
        if (qt.exact) return arcQuotientRounded(neg, qt.z, qt.e, true, rounding, ctxnull);
    }
    return base2_float_kernel.base2FloatAngle(.ARC_FUNCTION_ATAN2, pi, neg, left, yc, yq, xc, xq, rounding, ctxnull);
}

/// atan or atanPi
fn arcTangent(pi: bool, x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = arcTangent(pi, x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isNaN(x)) return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    const neg = d.d128_signFlag(x);
    if (d.d128_isInfinite(x)) return if (pi) arcExact(neg, 5, -1, ctxnull) else arcHalfPi(neg, rounding, ctxnull); // 9.2.1
    if (d.d128_isZero(x)) return d.d128_zero(neg, 0);
    const c: u128 = d.d128_u128(x).v;
    const q = d.d128_qExp(x);
    const n = ft.digitLen_u128(fx.lo64(c), fx.hi64(c));
    if (pi and (q + n == 1) and (q <= 0) and (c == mpe.powerOfTen128(n - 1))) {
        return arcExact(neg, 25, -2, ctxnull); // atanPi(+-1)
    }
    if (!pi and (q + n <= -20)) return fpe.fixedNudge(neg, c, q, false, rounding, ctxnull); // x - x^3/3
    return inverseTrigImpl(pi, neg, false, c, q, 1, 0, rounding, ctxnull);
}

/// asin, acos or their half-revolution forms
fn arcSineCosine(acos: bool, pi: bool, x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = arcSineCosine(acos, pi, x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isNaN(x)) return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    if (d.d128_isInfinite(x)) return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .OUTSIDE_DOMAIN, d.D128_QNAN0);
    const neg = d.d128_signFlag(x);
    if (d.d128_isZero(x)) {
        if (!acos) return d.d128_zero(neg, 0);
        return if (pi) arcExact(false, 5, -1, ctxnull) else arcHalfPi(false, rounding, ctxnull);
    }
    const c: u128 = d.d128_u128(x).v;
    const q = d.d128_qExp(x);
    const n = ft.digitLen_u128(fx.lo64(c), fx.hi64(c));
    const sci = q + n;
    if (sci >= 1) { // |x| at least 1
        if ((sci > 1) or (q > 0) or (mpe.powerOfTen128(n - 1) < c)) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .OUTSIDE_DOMAIN, d.D128_QNAN0);
        }
        if (!acos) return if (pi) arcExact(neg, 5, -1, ctxnull) else arcHalfPi(neg, rounding, ctxnull); // +-1
        if (!neg) return d.d128_zero(false, 0); // 9.2.1
        return if (pi) arcExact(false, 1, 0, ctxnull) else arcFullPi(false, rounding, ctxnull);
    }
    if (acos) {
        if (sci <= -36) { // pi/2 less x, x below a thousandth of a unit of pi/2's last digit
            if (pi) return fpe.fixedNudge(false, 5, -1, neg, rounding, ctxnull);
            return arcHalfPi(false, rounding, ctxnull);
        }
    } else if (!pi and (sci <= -20)) {
        return fpe.fixedNudge(neg, c, q, true, rounding, ctxnull); // x + x^3/6
    } else if (pi and (sci <= -40)) { // x / pi: as atanPi, the terms in x^3 below 10^-78 of it
        const qs = -40 - n;
        const e10 = q - qs;
        if (fpt.fixedPointAngle(true, neg, false, c, 1, qs, e10, rounding, ctxnull)) |r| return r;
        return base2_float_kernel.base2FloatAngle(.ARC_FUNCTION_ASIN, true, neg, false, c, q, 0, 0, rounding, ctxnull);
    }
    if (fpt.fixedPointArcSinCos(acos, pi, neg, c, q, rounding, ctxnull)) |r| return r;
    if (!acos and !pi and (sci <= -3)) {
        if (fpt.fixedPointArcNearZero(true, neg, c, 1, q, rounding, ctxnull)) |r| return r;
    }
    if (acos) return base2_float_kernel.base2FloatAngle(.ARC_FUNCTION_ACOS, pi, false, neg, 0, 0, c, q, rounding, ctxnull);
    return base2_float_kernel.base2FloatAngle(.ARC_FUNCTION_ASIN, pi, neg, false, c, q, 0, 0, rounding, ctxnull);
}

/// c 10^k, below 10^34
fn scaleTen(c_in: u128, k_in: i64) u128 {
    var c = c_in;
    var k = k_in;
    while (k > 0) : (k -= 19) {
        const t = ft.p10lo(if (k < 19) k else 19);
        c = fx.product(fx.lo64(c), t) +% (@as(u128, fx.hi64(c) *% t) << 64);
    }
    return c;
}

/// atan2 or atan2Pi of (y, x)
fn arcTangent2(pi: bool, y: D128, x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = arcTangent2(pi, y, x, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isNaN(y) or d.d128_isNaN(x)) return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, y, x);
    const neg = d.d128_signFlag(y);
    const left = d.d128_signFlag(x);
    const yinf = d.d128_isInfinite(y);
    const xinf = d.d128_isInfinite(x);
    const yzero = !yinf and d.d128_isZero(y);
    const xzero = !xinf and d.d128_isZero(x);
    // 9.2.1's special cases: constants, inexact unless 0 in radians, exact in half-revolutions
    if (yzero) {
        if (!left) return d.d128_zero(neg, 0);
        return if (pi) arcExact(neg, 1, 0, ctxnull) else arcFullPi(neg, rounding, ctxnull);
    }
    if (yinf) {
        if (xinf) {
            if (pi) return arcExact(neg, if (left) 75 else 25, -2, ctxnull);
            if (left) return arcConstant(neg, tt.TRIG_DEC_3PI_OVER_4_C, -33, tt.TRIG_DEC_3PI_OVER_4_ABOVE_HALF, rounding, ctxnull);
            return arcConstant(neg, tt.TRIG_DEC_PI_OVER_4_C, -34, tt.TRIG_DEC_PI_OVER_4_ABOVE_HALF, rounding, ctxnull);
        }
        return if (pi) arcExact(neg, 5, -1, ctxnull) else arcHalfPi(neg, rounding, ctxnull);
    }
    if (xinf) {
        if (!left) return d.d128_zero(neg, 0);
        return if (pi) arcExact(neg, 1, 0, ctxnull) else arcFullPi(neg, rounding, ctxnull);
    }
    if (xzero) return if (pi) arcExact(neg, 5, -1, ctxnull) else arcHalfPi(neg, rounding, ctxnull);
    const yc: u128 = d.d128_u128(y).v;
    const xc: u128 = d.d128_u128(x).v;
    const yq = d.d128_qExp(y);
    const xq = d.d128_qExp(x);
    if (pi) { // |y| = |x|: +-1/4 or +-3/4
        const ny = ft.digitLen_u128(fx.lo64(yc), fx.hi64(yc));
        const nx = ft.digitLen_u128(fx.lo64(xc), fx.hi64(xc));
        if (yq + ny == xq + nx) {
            // aligned: the one with the larger exponent times 10^(the difference), below 10^34
            const k = yq - xq;
            const a = if (k > 0) scaleTen(yc, k) else yc;
            const b = if (k < 0) scaleTen(xc, -k) else xc;
            if (a == b) return arcExact(neg, if (left) 75 else 25, -2, ctxnull);
        }
    }
    return inverseTrigImpl(pi, neg, left, yc, yq, xc, xq, rounding, ctxnull);
}

pub fn d128_asin_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return arcSineCosine(false, false, x, rounding, ctxnull);
}
pub fn d128_asin_tte(x: D128) D128 {
    return arcSineCosine(false, false, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_asin_rnd(x: D128, rnd: Round) D128 {
    return arcSineCosine(false, false, x, rnd, null);
}
pub fn d128_asin_ctx(x: D128, ctx: *Context) D128 {
    return arcSineCosine(false, false, x, ctx.round, ctx);
}

pub fn d128_acos_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return arcSineCosine(true, false, x, rounding, ctxnull);
}
pub fn d128_acos_tte(x: D128) D128 {
    return arcSineCosine(true, false, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_acos_rnd(x: D128, rnd: Round) D128 {
    return arcSineCosine(true, false, x, rnd, null);
}
pub fn d128_acos_ctx(x: D128, ctx: *Context) D128 {
    return arcSineCosine(true, false, x, ctx.round, ctx);
}

pub fn d128_atan_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return arcTangent(false, x, rounding, ctxnull);
}
pub fn d128_atan_tte(x: D128) D128 {
    return arcTangent(false, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_atan_rnd(x: D128, rnd: Round) D128 {
    return arcTangent(false, x, rnd, null);
}
pub fn d128_atan_ctx(x: D128, ctx: *Context) D128 {
    return arcTangent(false, x, ctx.round, ctx);
}

pub fn d128_asinPi_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return arcSineCosine(false, true, x, rounding, ctxnull);
}
pub fn d128_asinPi_tte(x: D128) D128 {
    return arcSineCosine(false, true, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_asinPi_rnd(x: D128, rnd: Round) D128 {
    return arcSineCosine(false, true, x, rnd, null);
}
pub fn d128_asinPi_ctx(x: D128, ctx: *Context) D128 {
    return arcSineCosine(false, true, x, ctx.round, ctx);
}

pub fn d128_acosPi_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return arcSineCosine(true, true, x, rounding, ctxnull);
}
pub fn d128_acosPi_tte(x: D128) D128 {
    return arcSineCosine(true, true, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_acosPi_rnd(x: D128, rnd: Round) D128 {
    return arcSineCosine(true, true, x, rnd, null);
}
pub fn d128_acosPi_ctx(x: D128, ctx: *Context) D128 {
    return arcSineCosine(true, true, x, ctx.round, ctx);
}

pub fn d128_atanPi_rnd_ctxnull(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return arcTangent(true, x, rounding, ctxnull);
}
pub fn d128_atanPi_tte(x: D128) D128 {
    return arcTangent(true, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_atanPi_rnd(x: D128, rnd: Round) D128 {
    return arcTangent(true, x, rnd, null);
}
pub fn d128_atanPi_ctx(x: D128, ctx: *Context) D128 {
    return arcTangent(true, x, ctx.round, ctx);
}

pub fn d128_atan2_rnd_ctxnull(y: D128, x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return arcTangent2(false, y, x, rounding, ctxnull);
}
pub fn d128_atan2_tte(y: D128, x: D128) D128 {
    return arcTangent2(false, y, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_atan2_rnd(y: D128, x: D128, rnd: Round) D128 {
    return arcTangent2(false, y, x, rnd, null);
}
pub fn d128_atan2_ctx(y: D128, x: D128, ctx: *Context) D128 {
    return arcTangent2(false, y, x, ctx.round, ctx);
}

pub fn d128_atan2Pi_rnd_ctxnull(y: D128, x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    return arcTangent2(true, y, x, rounding, ctxnull);
}
pub fn d128_atan2Pi_tte(y: D128, x: D128) D128 {
    return arcTangent2(true, y, x, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_atan2Pi_rnd(y: D128, x: D128, rnd: Round) D128 {
    return arcTangent2(true, y, x, rnd, null);
}
pub fn d128_atan2Pi_ctx(y: D128, x: D128, ctx: *Context) D128 {
    return arcTangent2(true, y, x, ctx.round, ctx);
}
