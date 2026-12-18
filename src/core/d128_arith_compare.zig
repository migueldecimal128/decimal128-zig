//! IEEE 754-2019 Section 5.6.1 comparison: the quiet and signaling tri-state cores over
//! Comparison754, the Int boundary shims (`d128_comparePartial`,
//! `d128_comparePartialSignaling`), the FNZ magnitude compare `cmpMagFnzFnz` (shared
//! with the other operations) with its binary-exponent bracket pre-check, and the
//! Boolean comparison predicates, each in a quiet and a `_ctx` form. NaN operands yield
//! UNORDERED; the quiet cores signal invalid only on sNaN, the signaling cores on any
//! NaN.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const InvalidCause = @import("invalid_cause.zig").InvalidCause;
const c754 = @import("comparison754.zig");
const Comparison754 = c754.Comparison754;
const bexp = @import("bexp_minmax.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const cmp_int_128x128 = @import("../primitive/u128_arith.zig").cmp_int_128x128;
const verify = @import("../verify.zig").verify;
const ft = @import("finalize_tte.zig"); // mul64, pow10_64

const LT = c754.CMP754_LT;
const EQ = c754.CMP754_EQ;
const GT = c754.CMP754_GT;
const UNORDERED = c754.CMP754_UNORDERED;

// MARK: - Tri-state cores

/// IEEE 754 quiet compare core. NaN operands yield `.unordered`.
/// Signaling NaNs do not signal under `Quiet` (flags discarded).
pub inline fn comparePartialQuiet754(x: D128, y: D128) Comparison754 {
    if (d.bothFinite(x, y)) {
        return compareFinFin(x, y);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return UNORDERED;
    }
    return compareNonFinite(x, y);
}

/// IEEE 754 signaling compare core. Same as `comparePartialQuiet754` but signals
/// invalid on any NaN (quiet or signaling). Under `Quiet`, signaling is a no-op.
pub inline fn comparePartialSignaling754(x: D128, y: D128) Comparison754 {
    if (d.bothFinite(x, y)) {
        return compareFinFin(x, y);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        ctx_mod.signalInvalidCompare_quiet();
        return UNORDERED;
    }
    return compareNonFinite(x, y);
}

// MARK: - One-word operands

/// Whether x and y are both finite with one-word coefficients: their high words hold
/// only the exponent and the sign. An infinity or a NaN has bits set there.
inline fn bothOneWord(x: D128, y: D128) bool {
    return ((x.ubdHi64 | y.ubdHi64) & ((@as(i64, 1) << 49) - 1)) == 0;
}

/// `compareOneWord` (Go's ubdCmpWord) returns -1, 0 or 1 as x is below, equal to or
/// above y, for x and y that pass `bothOneWord`. The coefficient of the operand with
/// the larger exponent is scaled by 10^gap, gap capped at 19 (a larger gap with a
/// nonzero coefficient decides by itself), and compared with the other after one
/// 64-by-64-bit multiply; the result is chosen without branches.
inline fn compareOneWord(x: D128, y: D128) i64 {
    const xCoefficient: u64 = @bitCast(x.ubdLo64);
    const yCoefficient: u64 = @bitCast(y.ubdLo64);
    // The sign that counts: a zero is not negative.
    const xNegative: i64 = @bitCast((@as(u64, @bitCast(x.ubdHi64)) >> 49) & ((xCoefficient | (0 -% xCoefficient)) >> 63) & 1);
    const yNegative: i64 = @bitCast((@as(u64, @bitCast(y.ubdHi64)) >> 49) & ((yCoefficient | (0 -% yCoefficient)) >> 63) & 1);
    const gap = (x.ubdHi64 >> 50) - (y.ubdHi64 >> 50);
    const swapped = gap >> 63; // all ones if x has the smaller exponent, and y is scaled
    const difference = (xCoefficient ^ yCoefficient) & @as(u64, @bitCast(swapped));
    const scaled = xCoefficient ^ difference;
    const other = yCoefficient ^ difference;
    const gapMagnitude = (gap ^ swapped) - swapped;
    const product = ft.mul64(scaled, ft.pow10_64(if (gapMagnitude < 19) gapMagnitude else 19));
    const far = (@as(u64, @bitCast(19 - gapMagnitude)) >> 63) & ((scaled | (0 -% scaled)) >> 63);
    const below: i64 = @intFromBool(product.lo < other);
    const above: i64 = @intFromBool(other < product.lo);
    const beyond: i64 = @bitCast(((product.hi | (0 -% product.hi)) >> 63) | far);
    var order = (above | beyond) - (below & ~beyond);
    order = (order ^ swapped) - swapped; // reversed if the operands were swapped
    order = (order ^ -xNegative) + xNegative; // reversed for a negative x
    const signOrder = yNegative - xNegative; // the order when the signs differ
    const signsDiffer = -(signOrder & 1);
    return (order & ~signsDiffer) | (signOrder & signsDiffer);
}

/// -1, 0 or 1 for x and y whose high words are equal and hold no coefficient bits:
/// the same sign and exponent, one-word coefficients. The coefficients compare as
/// they are, reversed for a negative sign (two zeros of one sign are equal).
inline fn compareSameHighWord(x: D128, y: D128) i64 {
    const xCoefficient: u64 = @bitCast(x.ubdLo64);
    const yCoefficient: u64 = @bitCast(y.ubdLo64);
    const order = @as(i64, @intFromBool(xCoefficient > yCoefficient)) - @as(i64, @intFromBool(xCoefficient < yCoefficient));
    const negative: i64 = @bitCast((@as(u64, @bitCast(x.ubdHi64)) >> 49) & 1);
    return (order ^ -negative) + negative;
}

/// Whether x and y have equal high words that hold no coefficient bits (the test of
/// d128_add_tte's inline entry): finite, one-word, the same sign and exponent.
inline fn sameHighWordOneWord(x: D128, y: D128) bool {
    const xh: u64 = @bitCast(x.ubdHi64);
    return ((xh ^ @as(u64, @bitCast(y.ubdHi64))) | (xh << 15)) == 0;
}

/// For one-word x and y, the order when a zero or the signs decide it: a zero against
/// a zero is equal, a zero against a nonzero or a negative against a positive goes by
/// the signs. Null when both are nonzero with one sign.
inline fn compareOneWordBySign(x: D128, y: D128) ?i64 {
    const xCoefficient = x.ubdLo64;
    const yCoefficient = y.ubdLo64;
    const xNegative = (x.ubdHi64 >> 49) & 1;
    const yNegative = (y.ubdHi64 >> 49) & 1;
    if (xCoefficient != 0 and yCoefficient != 0 and xNegative == yNegative) {
        return null;
    }
    // x's signed sense: -1, 0 or 1; the same for y; their difference's sign orders them.
    const xSense: i64 = if (xCoefficient == 0) 0 else 1 - 2 * xNegative;
    const ySense: i64 = if (yCoefficient == 0) 0 else 1 - 2 * yNegative;
    return @as(i64, @intFromBool(xSense > ySense)) - @as(i64, @intFromBool(xSense < ySense));
}

/// The quiet compare past the inline test: one-word operands by the branch-free path,
/// everything else by the general core. Out of line, like d128_add_slow_tte.
noinline fn comparePartialQuiet754Slow(x: D128, y: D128) Comparison754 {
    if (bothOneWord(x, y)) {
        if (compareOneWordBySign(x, y)) |order| {
            return order + 1; // LT, EQ or GT
        }
        return compareOneWord(x, y) + 1;
    }
    return comparePartialQuiet754(x, y);
}

/// The signaling compare past the inline test (a finite one-word pair signals
/// nothing).
noinline fn comparePartialSignaling754Slow(x: D128, y: D128) Comparison754 {
    if (bothOneWord(x, y)) {
        if (compareOneWordBySign(x, y)) |order| {
            return order + 1; // LT, EQ or GT
        }
        return compareOneWord(x, y) + 1;
    }
    return comparePartialSignaling754(x, y);
}

/// The quiet core for the entries without a context: inline, the same sign and exponent
/// with one-word coefficients, then any other pair of one-word coefficients
/// (compareOneWord); every other pair goes to comparePartialQuiet754Slow. Taking the
/// second one-word case inline keeps a call off it (in decimal128-c it cost POWER9
/// taxi_trips and tax_preparation time).
inline fn comparePartialQuiet754WithWordPath(x: D128, y: D128) Comparison754 {
    if (sameHighWordOneWord(x, y)) {
        return compareSameHighWord(x, y) + 1; // LT, EQ or GT
    }
    if (bothOneWord(x, y)) {
        return compareOneWord(x, y) + 1; // LT, EQ or GT
    }
    return comparePartialQuiet754Slow(x, y);
}

/// The signaling core for the entries without a context, as the quiet one.
inline fn comparePartialSignaling754WithWordPath(x: D128, y: D128) Comparison754 {
    if (sameHighWordOneWord(x, y)) {
        return compareSameHighWord(x, y) + 1; // LT, EQ or GT
    }
    if (bothOneWord(x, y)) {
        return compareOneWord(x, y) + 1; // LT, EQ or GT
    }
    return comparePartialSignaling754Slow(x, y);
}

// MARK: - Public Int boundary (CMP754_* codes)

/// IEEE 754 quiet compare. Returns a `CMP754_*` code; NaN operands yield
/// `CMP754_UNORDERED`.
pub inline fn d128_comparePartial(x: D128, y: D128) i64 {
    return comparePartialQuiet754WithWordPath(x, y);
}
/// IEEE 754 signaling compare. As `d128_comparePartial`, but signals invalid on any
/// NaN. Returns a `CMP754_*` code.
pub inline fn d128_comparePartialSignaling(x: D128, y: D128) i64 {
    return comparePartialSignaling754WithWordPath(x, y);
}

/// Magnitude compare of two finite-nonzero values: -1 / 0 / +1. Shared with the
/// add and subtract cores.
pub fn cmpMagFnzFnz(x: D128, y: D128) i64 {
    verify(d.d128_isFNZ(x) and d.d128_isFNZ(y), "");
    const qDelta = d.d128_qExp(x) - d.d128_qExp(y);
    if (qDelta >= 34) {
        return 1;
    }
    if (qDelta <= -34) {
        return -1;
    }
    const xCoeff = d.d128_u128(x);
    const yCoeff = d.d128_u128(y);
    const xBitLen = calc.bitLen_int_128(xCoeff.dw0(), xCoeff.dw1());
    const yBitLen = calc.bitLen_int_128(yCoeff.dw0(), yCoeff.dw1());
    const xDigitLen = calc.digitLen_int_128_withBitLen(xCoeff.dw0(), xCoeff.dw1(), xBitLen);
    const yDigitLen = calc.digitLen_int_128_withBitLen(yCoeff.dw0(), yCoeff.dw1(), yBitLen);
    const cmpBExp = compareBExpMagnitudeFnzFnz(d.d128_qExp(x), xBitLen, xDigitLen, d.d128_qExp(y), yBitLen, yDigitLen);
    if (cmpBExp != 0) {
        return cmpBExp;
    }
    var xAligned = xCoeff;
    var yAligned = yCoeff;
    // |qDelta| is bounded by digitLen_max (34 for decimal128) because sciExps
    // match, so qDelta = digitLen_y - digitLen_x. The binary-bracket pre-check
    // makes typical qDelta small but doesn't tighten this worst-case bound.
    if (qDelta > 0) {
        xAligned = mulPow10_128_128(xAligned.dw0(), xAligned.dw1(), qDelta);
    } else if (qDelta < 0) {
        yAligned = mulPow10_128_128(yAligned.dw0(), yAligned.dw1(), -qDelta);
    }
    return cmp_int_128x128(xAligned.dw0(), xAligned.dw1(), yAligned.dw0(), yAligned.dw1());
}

fn compareBExpMagnitudeFnzFnz(xQExp: i64, xBitLen: i64, xDigitLen: i64, yQExp: i64, yBitLen: i64, yDigitLen: i64) i64 {
    const xE = eExpFnz(xQExp, xDigitLen);
    const yE = eExpFnz(yQExp, yDigitLen);
    if (xE != yE) {
        return ((xE - yE) >> 63) | 1; // -1 or 1
    }
    if (bexp.calcBExpMin(xBitLen, xQExp) > bexp.calcBExpMax(yBitLen, yQExp)) {
        return 1;
    }
    if (bexp.calcBExpMax(xBitLen, xQExp) < bexp.calcBExpMin(yBitLen, yQExp)) {
        return -1;
    }
    return 0;
}

inline fn eExpFnz(qExp: i64, digitLen: i64) i64 {
    verify(digitLen > 0, "");
    return qExp + digitLen - 1;
}
// Quiet, no-ctx

pub inline fn d128_isEqual(x: D128, y: D128) bool {
    return comparePartialQuiet754WithWordPath(x, y) == EQ;
}
pub inline fn d128_isNotEqual(x: D128, y: D128) bool {
    return comparePartialQuiet754WithWordPath(x, y) != EQ;
}
pub inline fn d128_isLess(x: D128, y: D128) bool {
    return comparePartialQuiet754WithWordPath(x, y) == LT;
}
pub inline fn d128_isLessEqual(x: D128, y: D128) bool {
    const r = comparePartialQuiet754WithWordPath(x, y);
    return (r == LT) or (r == EQ);
}
pub inline fn d128_isGreater(x: D128, y: D128) bool {
    return comparePartialQuiet754WithWordPath(x, y) == GT;
}
pub inline fn d128_isGreaterEqual(x: D128, y: D128) bool {
    const r = comparePartialQuiet754WithWordPath(x, y);
    return (r == GT) or (r == EQ);
}
pub inline fn d128_isUnordered(x: D128, y: D128) bool {
    return comparePartialQuiet754WithWordPath(x, y) == UNORDERED;
}
pub inline fn d128_isOrdered(x: D128, y: D128) bool {
    return comparePartialQuiet754WithWordPath(x, y) != UNORDERED;
}
/// `not(x > y)` -- true when `x <= y` or unordered. Distinct from
/// `isLessEqual` because NaN cases differ: this returns true on
/// unordered, the other false.
pub inline fn d128_isNotGreater(x: D128, y: D128) bool {
    return comparePartialQuiet754WithWordPath(x, y) != GT;
}
/// `not(x < y)` -- true when `x >= y` or unordered.
pub inline fn d128_isNotLess(x: D128, y: D128) bool {
    return comparePartialQuiet754WithWordPath(x, y) != LT;
}
/// True when `x > y` or unordered.
pub inline fn d128_isGreaterUnordered(x: D128, y: D128) bool {
    const r = comparePartialQuiet754WithWordPath(x, y);
    return (r == GT) or (r == UNORDERED);
}
/// True when `x < y` or unordered.
pub inline fn d128_isLessUnordered(x: D128, y: D128) bool {
    const r = comparePartialQuiet754WithWordPath(x, y);
    return (r == LT) or (r == UNORDERED);
}

// Signaling, no-ctx

pub inline fn d128_isEqualSignaling(x: D128, y: D128) bool {
    return comparePartialSignaling754WithWordPath(x, y) == EQ;
}

pub inline fn d128_isNotEqualSignaling(x: D128, y: D128) bool {
    return comparePartialSignaling754WithWordPath(x, y) != EQ;
}

pub inline fn d128_isLessSignaling(x: D128, y: D128) bool {
    return comparePartialSignaling754WithWordPath(x, y) == LT;
}

pub inline fn d128_isLessEqualSignaling(x: D128, y: D128) bool {
    const r = comparePartialSignaling754WithWordPath(x, y);
    return (r == LT) or (r == EQ);
}

pub inline fn d128_isGreaterSignaling(x: D128, y: D128) bool {
    return comparePartialSignaling754WithWordPath(x, y) == GT;
}

pub inline fn d128_isGreaterEqualSignaling(x: D128, y: D128) bool {
    const r = comparePartialSignaling754WithWordPath(x, y);
    return (r == GT) or (r == EQ);
}

pub inline fn d128_isUnorderedSignaling(x: D128, y: D128) bool {
    return comparePartialSignaling754WithWordPath(x, y) == UNORDERED;
}

pub inline fn d128_isOrderedSignaling(x: D128, y: D128) bool {
    return comparePartialSignaling754WithWordPath(x, y) != UNORDERED;
}

pub inline fn d128_isNotGreaterSignaling(x: D128, y: D128) bool {
    return comparePartialSignaling754WithWordPath(x, y) != GT;
}

pub inline fn d128_isNotLessSignaling(x: D128, y: D128) bool {
    return comparePartialSignaling754WithWordPath(x, y) != LT;
}

pub inline fn d128_isGreaterUnorderedSignaling(x: D128, y: D128) bool {
    const r = comparePartialSignaling754WithWordPath(x, y);
    return (r == GT) or (r == UNORDERED);
}

pub inline fn d128_isLessUnorderedSignaling(x: D128, y: D128) bool {
    const r = comparePartialSignaling754WithWordPath(x, y);
    return (r == LT) or (r == UNORDERED);
}

fn compareFinFin(x: D128, y: D128) Comparison754 {
    verify(d.bothFinite(x, y), "");
    if (d.d128_isZER(x)) {
        if (d.d128_isZER(y)) {
            return EQ;
        }
        return if (d.d128_signFlag(y)) GT else LT;
    }
    if (d.d128_isZER(y)) {
        return if (d.d128_signFlag(x)) LT else GT;
    }
    const xSignFlag = d.d128_signFlag(x);
    if (xSignFlag != d.d128_signFlag(y)) {
        return if (xSignFlag) LT else GT;
    }
    const cmpMag = cmpMagFnzFnz(x, y);
    if (cmpMag == 0) {
        return EQ;
    }
    const signed_ = if (xSignFlag) -cmpMag else cmpMag;
    return c754.comparison754_fromSignum(signed_);
}

fn compareNonFinite(x: D128, y: D128) Comparison754 {
    verify(!d.d128_isNAN(x) and !d.d128_isNAN(y), "");
    verify(d.d128_isINF(x) or d.d128_isINF(y), "");
    if (d.d128_isINF(x) and d.d128_isINF(y)) {
        if (d.d128_signFlag(x) == d.d128_signFlag(y)) {
            return EQ;
        }
        return if (d.d128_signFlag(x)) LT else GT;
    }
    if (d.d128_isINF(x)) {
        return if (d.d128_signFlag(x)) LT else GT;
    }
    return if (d.d128_signFlag(y)) GT else LT;
}

pub fn comparePartialQuiet754_ctx(x: D128, y: D128, ctx: *Context) Comparison754 {
    if (d.bothFinite(x, y)) {
        return compareFinFin(x, y);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        if (d.d128_isSNAN(x) or d.d128_isSNAN(y)) {
            _ = ctx_mod.ctxSignalInvalidOperation_ctxnull(ctx, .SNAN_OPERAND, d.D128_QNAN0);
        }
        return UNORDERED;
    }
    return compareNonFinite(x, y);
}

pub fn comparePartialSignaling754_ctx(x: D128, y: D128, ctx: *Context) Comparison754 {
    if (d.bothFinite(x, y)) {
        return compareFinFin(x, y);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        const cause: InvalidCause = if (d.d128_isSNAN(x) or d.d128_isSNAN(y)) .SNAN_OPERAND else .NAN_OPERAND;
        _ = ctx_mod.ctxSignalInvalidOperation_ctxnull(ctx, cause, d.D128_QNAN0);
        return UNORDERED;
    }
    return compareNonFinite(x, y);
}

pub fn d128_comparePartial_ctx(x: D128, y: D128, ctx: *Context) i64 {
    return comparePartialQuiet754_ctx(x, y, ctx);
}

pub fn d128_comparePartialSignaling_ctx(x: D128, y: D128, ctx: *Context) i64 {
    return comparePartialSignaling754_ctx(x, y, ctx);
}

// Quiet, ctx

pub fn d128_isEqual_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialQuiet754_ctx(x, y, ctx) == EQ;
}
pub fn d128_isNotEqual_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialQuiet754_ctx(x, y, ctx) != EQ;
}
pub fn d128_isLess_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialQuiet754_ctx(x, y, ctx) == LT;
}
pub fn d128_isLessEqual_ctx(x: D128, y: D128, ctx: *Context) bool {
    const r = comparePartialQuiet754_ctx(x, y, ctx);
    return (r == LT) or (r == EQ);
}
pub fn d128_isGreater_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialQuiet754_ctx(x, y, ctx) == GT;
}
pub fn d128_isGreaterEqual_ctx(x: D128, y: D128, ctx: *Context) bool {
    const r = comparePartialQuiet754_ctx(x, y, ctx);
    return (r == GT) or (r == EQ);
}
pub fn d128_isUnordered_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialQuiet754_ctx(x, y, ctx) == UNORDERED;
}
pub fn d128_isOrdered_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialQuiet754_ctx(x, y, ctx) != UNORDERED;
}
pub fn d128_isNotGreater_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialQuiet754_ctx(x, y, ctx) != GT;
}
pub fn d128_isNotLess_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialQuiet754_ctx(x, y, ctx) != LT;
}
pub fn d128_isGreaterUnordered_ctx(x: D128, y: D128, ctx: *Context) bool {
    const r = comparePartialQuiet754_ctx(x, y, ctx);
    return (r == GT) or (r == UNORDERED);
}
pub fn d128_isLessUnordered_ctx(x: D128, y: D128, ctx: *Context) bool {
    const r = comparePartialQuiet754_ctx(x, y, ctx);
    return (r == LT) or (r == UNORDERED);
}
// Signaling, ctx

pub fn d128_isEqualSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialSignaling754_ctx(x, y, ctx) == EQ;
}
pub fn d128_isNotEqualSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialSignaling754_ctx(x, y, ctx) != EQ;
}
pub fn d128_isLessSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialSignaling754_ctx(x, y, ctx) == LT;
}
pub fn d128_isLessEqualSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    const r = comparePartialSignaling754_ctx(x, y, ctx);
    return (r == LT) or (r == EQ);
}
pub fn d128_isGreaterSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialSignaling754_ctx(x, y, ctx) == GT;
}
pub fn d128_isGreaterEqualSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    const r = comparePartialSignaling754_ctx(x, y, ctx);
    return (r == GT) or (r == EQ);
}
pub fn d128_isUnorderedSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialSignaling754_ctx(x, y, ctx) == UNORDERED;
}
pub fn d128_isOrderedSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialSignaling754_ctx(x, y, ctx) != UNORDERED;
}
pub fn d128_isNotGreaterSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialSignaling754_ctx(x, y, ctx) != GT;
}
pub fn d128_isNotLessSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return comparePartialSignaling754_ctx(x, y, ctx) != LT;
}
pub fn d128_isGreaterUnorderedSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    const r = comparePartialSignaling754_ctx(x, y, ctx);
    return (r == GT) or (r == UNORDERED);
}
pub fn d128_isLessUnorderedSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    const r = comparePartialSignaling754_ctx(x, y, ctx);
    return (r == LT) or (r == UNORDERED);
}

// MARK: - Tests

// comparePartial ordering (finite, cohorts, signed zeros, NaN-unordered,
// infinities), the signaling-on-sNaN flag behavior, and the derived quiet/
// signaling predicate spellings are all reconciled by the shared Rosetta corpus
// (dectest dqCompare / dqCompareSig / dqCompareTotal + native compare / isequal /
// isless). The public wrapper predicate methods keep their own idiom tests.
