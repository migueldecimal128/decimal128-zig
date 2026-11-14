//! compound(x, n) = (1 + x)^n — IEEE 754-2019 §9.2, ported from the Swift
//! reference (D128Compound.swift): form t = 1 + x, reject x < −1, then raise t to
//! the n -- never from a t rounded to 34 digits, whose error the power multiplies
//! by |n| (CompoundD48OnePlusXWorkOrder.md). Three cases by the digit span of 1 + x:
//!   - at most 34 digits: t is an exact D128, so the D128 add and pown are already
//!     correctly rounded (the fast path, and the common case for rates);
//!   - 35..48 digits: t is exact in D48;
//!   - more than 48: t is 1 + x rounded to odd at 48 digits, which keeps the side
//!     of the dropped part for the final rounding in the directed modes.
//! Past the fast path, t^n runs on pown's D48 bodies (n = 2 and n = −1 included,
//! CX-3) and is rounded once; n = 1 is the single D128 add. x = −1 (t = 0) and the
//! special classes are handled directly; a zero result carries the preferred
//! exponent ⌊|n|·min(0, Q(x))⌋, formed in i128 (n may be minInt(i64)).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const add = @import("d128_arith_add.zig");
const pown = @import("d128_pown.zig");
const compare = @import("d128_arith_compare.zig");
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const addsub48 = @import("d48_addsub.zig");
const logd48 = @import("d128_log_d48.zig");
const U320 = @import("../primitive/u320.zig").U320;
const u320mul = @import("../primitive/u320_mul.zig");
const u320pow10 = @import("../primitive/u320_pow10.zig");
const recip320 = @import("../primitive/div_pow10_recipmul320.zig");
const residue = @import("../primitive/residue.zig");
const verify = @import("../verify.zig").verify;

pub fn d128_compound_tte(x: D128, n: i64) D128 {
    return d128_compound_rnd_ctxnull(x, n, Round.ROUND_TIES_TO_EVEN, null);
}

pub fn d128_compound_rnd(x: D128, n: i64, rnd: Round) D128 {
    return d128_compound_rnd_ctxnull(x, n, rnd, null);
}

pub fn d128_compound_ctx(x: D128, n: i64, ctx: *Context) D128 {
    return d128_compound_rnd_ctxnull(x, n, ctx.round, ctx);
}

pub fn d128_compound_rnd_ctxnull(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            return d.d128_fromInt64(1); // (1 ± 0)^n = 1
        }
        return compoundFNZ(x, n, rounding, ctxnull);
    }
    if (d.d128_isNAN(x)) {
        if (n == 0 and d.d128_isQNAN(x)) {
            return d.d128_fromInt64(1);
        }
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .COMPOUND_X_LT_NEG_ONE, d.D128_QNAN0); // −inf < −1
    }
    if (n > 0) {
        return d.D128_POS_INFINITY;
    }
    if (n == 0) {
        return d.d128_fromInt64(1);
    }
    return d.d128_zero(false, 0); // n < 0 → +0
}

fn compoundFNZ(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    // |n| > 2^31: pown's log route on ε = x itself, with the tiny rule; neither
    // t = 1 + x nor round-to-odd (PownLargeNWorkOrder.md LN-4).
    if (@abs(n) > pown.POWN_LARGE_N) {
        if (d.d128_signFlag(x)) {
            const cmp = compare.cmpMagFnzFnz(x, d.d128_fromInt64(1));
            if (cmp > 0) {
                return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .COMPOUND_X_LT_NEG_ONE, d.D128_QNAN0); // x < −1
            }
            if (cmp == 0) {
                return compoundMinusOne(x, n, ctxnull);
            }
        }
        const eps = logd48.d48_fromD128(x, d.d128_signFlag(x));
        return compoundZeroResult(x, n, pown.pown_largeN(eps, n, false, true, rounding, ctxnull));
    }
    const span = compoundOnePlusXSpan(x);
    if (span <= 34) {
        // 1 + x is an exact D128: the add below never rounds.
        const t = add.d128_add_rnd_ctxnull(d.d128_fromInt64(1), x, rounding, ctxnull);
        if (d.d128_signFlag(t) and !d.d128_isZER(t)) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .COMPOUND_X_LT_NEG_ONE, d.D128_QNAN0); // x < −1
        }
        if (n == 0) {
            return d.d128_fromInt64(1);
        }
        if (d.d128_isZER(t)) {
            return compoundMinusOne(x, n, ctxnull);
        }
        return compoundZeroResult(x, n, pown.d128_pown_rnd_ctxnull(t, n, rounding, ctxnull));
    }
    // t = 1 + x in D48. Rounding to 48 digits never changes the sign or makes a
    // non-zero sum zero, so the sign and zero tests below are exact.
    var t = addsub48.d48_add(d48mod.d48_fromInt32(1), logd48.d48_fromD128(x, d.d128_signFlag(x)));
    if (d48mod.d48_signFlag(t) and !d48mod.d48_isZero(t)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .COMPOUND_X_LT_NEG_ONE, d.D128_QNAN0); // x < −1
    }
    if (n == 0) {
        return d.d128_fromInt64(1);
    }
    if (d48mod.d48_isZero(t)) {
        return compoundMinusOne(x, n, ctxnull);
    }
    if (n == 1) {
        return add.d128_add_rnd_ctxnull(d.d128_fromInt64(1), x, rounding, ctxnull); // one rounding already
    }
    if (span > d48mod.D48_DIGITS) {
        t = compoundRoundToOdd(x, t);
    }
    return compoundZeroResult(x, n, compoundPowerD48(t, span <= d48mod.D48_DIGITS, n, rounding, ctxnull));
}

/// x = −1 exactly (n != 0): +∞ with divideByZero for n < 0, else +0 with the
/// preferred exponent ⌊n·min(0, Q(x))⌋.
fn compoundMinusOne(x: D128, n: i64, ctxnull: ?*Context) D128 {
    if (n < 0) {
        return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, false); // +inf
    }
    const nCapped: i64 = if (n < 10000) n else 10000;
    const qx = d.d128_qExp(x);
    return d.d128_zero(false, nCapped * (if (qx < 0) qx else 0));
}

/// A zero power takes the preferred exponent ⌊|n|·min(0, Q(x))⌋.
fn compoundZeroResult(x: D128, n: i64, result: D128) D128 {
    if (d.d128_isZER(result)) {
        const qx = d.d128_qExp(x);
        const qp: i128 = @as(i128, @abs(n)) * @as(i128, if (qx < 0) qx else 0);
        return d.d128_zero(false, @intCast(std.math.clamp(qp, -6176, 6111)));
    }
    return result;
}

/// t^n (n ∉ {0, 1}) for t = 1 + x > 0 held in D48, rounded once into decimal128.
/// `tExact`: t is 1 + x exactly (else it is rounded to odd and the result inexact).
fn compoundPowerD48(t: D48, tExact: bool, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    // The exact rules need t exact and its stripped coefficient in a U128.
    var s = t;
    var rulesApply = false;
    if (tExact) {
        s = compoundStripToU128(t);
        rulesApply = (s.coeffDw2 == 0);
    }
    const sc: u128 = (@as(u128, @as(u64, @bitCast(s.coeffDw1))) << 64) | @as(u64, @bitCast(s.coeffDw0));
    if (n > 0) {
        const exact = rulesApply and pown.pown_positiveExactCoeff(sc, @intCast(n));
        return pown.pown_d48Positive(t, @intCast(n), exact, rounding, ctxnull);
    }
    const absPow: u64 = @abs(n);
    if (rulesApply) {
        // The preferred exponent is −absPow·Q(t), from t before stripping.
        if (pown.pown_negativeExactCoeff(false, sc, d48mod.d48_qExp(s), d48mod.d48_qExp(t), absPow, rounding, ctxnull)) |exact| {
            return exact;
        }
    }
    return pown.pown_d48Negative(t, absPow, rounding, ctxnull);
}

/// The digit span of 1 + x: from 10^max(sciExp(x), 0) down to 10^min(qExp(x), 0).
/// A span of at most k means 1 + x is exact in k digits. Over 48 it is not exact:
/// that needs |x| < 10^−14 or x >= 10^48, where nothing cancels. (Cancellation only
/// shortens span-35 sums, x in (−1, −0.1] with qExp −34; they take the D48 path.)
fn compoundOnePlusXSpan(x: D128) i64 {
    const se = d.d128_sciExp(x);
    const q = d.d128_qExp(x);
    return @max(se, 0) - @min(q, 0) + 1;
}

/// 1 + x rounded to odd at 48 digits, from t = 1 + x rounded ties-to-even (span >
/// 48). Round-to-odd truncates and, if anything was dropped, makes the last digit
/// odd: of the two 48-digit neighbours of 1 + x exactly one is odd, and t is one
/// of them. If t is even, step one unit toward 1 + x. The side comes from the
/// residual r = (1 + x) − t, whose inner difference is exact in D48: span > 48
/// means x >= 10^48 (t − x is a few units of t's last digit) or |x| < 10^−14
/// (t − 1 has at most 34 digits); the outer one only needs its sign, which
/// rounding keeps.
fn compoundRoundToOdd(x: D128, t48: D48) D48 {
    const one = d48mod.d48_fromInt32(1);
    const x48 = logd48.d48_fromD128(x, d.d128_signFlag(x));
    const r = if (d.d128_sciExp(x) >= d48mod.D48_DIGITS)
        addsub48.d48_subtract(one, addsub48.d48_subtract(t48, x48))
    else
        addsub48.d48_subtract(x48, addsub48.d48_subtract(t48, one));
    if (d48mod.d48_isZero(r)) {
        return t48; // 1 + x was exact after all
    }
    // Put t on the 48-digit grid so a unit is its last digit.
    var c = d48mod.d48_u320(t48);
    var q = d48mod.d48_qExp(t48);
    const len = u320pow10.digitLen_320(c);
    if (len < d48mod.D48_DIGITS) {
        c = u320mul.mulPow10_320(c, d48mod.D48_DIGITS - len);
        q -= d48mod.D48_DIGITS - len;
    }
    if ((c.v & 1) == 0) {
        // t is even: 999…9 is odd, so a step up never reaches 49 digits.
        c = U320{ .v = if (d48mod.d48_signFlag(r)) c.v - 1 else c.v + 1 };
    }
    return d48mod.d48_fromSignQExp_64x64x64(false, q, c.dw0(), c.dw1(), c.dw2());
}

/// t with trailing zeros stripped while its coefficient needs the third limb.
/// A stripped coefficient >= 2^128 satisfies neither exact rule for t = 1 + x
/// with a 34-digit x: c'^n < 10^34 fails outright, and c' = 5^b >= 2^128 (b = 56,
/// m = 2) would need x to span at least 39 digits.
fn compoundStripToU128(t: D48) D48 {
    var c = d48mod.d48_u320(t);
    var q = d48mod.d48_qExp(t);
    while (c.dw2() != 0) {
        const qr = recip320.divPow10_q320res_320_recipmul_1(c);
        if (qr.residue != residue.RESIDUE_EXACT) {
            break;
        }
        c = qr.quot();
        q += 1;
    }
    return d48mod.d48_fromSignQExp_64x64x64(false, q, c.dw0(), c.dw1(), c.dw2());
}
// MARK: - Tests

const print = @import("d128_print.zig");
const expect = std.testing.expect;

fn approx(x: D128, comptime lit: []const u8) bool {
    var buf: [64]u8 = undefined;
    const nn = print.d128_format(x, print.FORMAT_AUTO, &buf);
    return std.mem.startsWith(u8, buf[0..@intCast(nn)], lit);
}

test "compound = (1+x)^n" {
    // compound(0.05, 3) = 1.05^3 = 1.157625.
    try expect(approx(d128_compound_tte(d.decimalFNZ_64x64(false, -2, 5, 0), 3), "1.157625"));
    // compound(x, 0) = 1; compound(0, n) = 1.
    try expect(d.d128_u128(d128_compound_tte(d.decimalFNZ_64x64(false, -2, 5, 0), 0)).v == 1);
    try expect(d.d128_u128(d128_compound_tte(d.d128_zero(false, 0), 5)).v == 1);
}

test "compound edge cases" {
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    // x < -1 → NaN + invalid.
    try expect(d.d128_isQNAN(d128_compound_ctx(d.decimalFNZ_64x64(true, 0, 2, 0), 3, &ctx)) and ctx.isSet(.INVALID_OPERATION));
    // x = -1 exactly, n > 0 → +0.
    try expect(d.d128_isZER(d128_compound_tte(d.decimalFNZ_64x64(true, 0, 1, 0), 3)));
    // x = -1, n < 0 → +inf.
    try expect(d.d128_isINF(d128_compound_ctx(d.decimalFNZ_64x64(true, 0, 1, 0), -2, &ctx)) and ctx.isSet(.DIVISION_BY_ZERO));
}
