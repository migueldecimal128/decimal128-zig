//! IEEE 754 comparison: the tri-state cores, the Int boundary shims, the
//! magnitude compare (shared with add/sub/mul), and the 22 required predicates
//! (quiet + signaling), in both quiet and ctx-aware forms.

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

const LT = c754.CMP754_LT;
const EQ = c754.CMP754_EQ;
const GT = c754.CMP754_GT;
const UNORDERED = c754.CMP754_UNORDERED;

// MARK: - Magnitude compare (FNZ vs FNZ)

inline fn eExpFnz(qExp: i64, digitLen: i64) i64 {
    verify(digitLen > 0, "");
    return qExp + digitLen - 1;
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

pub fn cmpMagFnzFnz(x: D128, y: D128) i64 {
    verify(d.d128_isFNZ(x) and d.d128_isFNZ(y), "");
    var qDelta = d.d128_qExp(x) - d.d128_qExp(y);
    if (qDelta >= 34) return 1;
    if (qDelta <= -34) return -1;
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
    qDelta = d.d128_qExp(x) - d.d128_qExp(y);
    if (qDelta > 0) {
        xAligned = mulPow10_128_128(xAligned.dw0(), xAligned.dw1(), qDelta);
    } else if (qDelta < 0) {
        yAligned = mulPow10_128_128(yAligned.dw0(), yAligned.dw1(), -qDelta);
    }
    return cmp_int_128x128(xAligned.dw0(), xAligned.dw1(), yAligned.dw0(), yAligned.dw1());
}

// MARK: - Result-returning helpers

fn compareFinFin(x: D128, y: D128) Comparison754 {
    verify(d.bothFinite(x, y), "");
    if (d.d128_isZER(x)) {
        if (d.d128_isZER(y)) return EQ;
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
    if (cmpMag == 0) return EQ;
    const signed_ = if (xSignFlag) -cmpMag else cmpMag;
    return c754.comparison754_fromSignum(signed_);
}

fn compareNonFinite(x: D128, y: D128) Comparison754 {
    verify(!d.d128_isNAN(x) and !d.d128_isNAN(y), "");
    verify(d.d128_isINF(x) or d.d128_isINF(y), "");
    if (d.d128_isINF(x) and d.d128_isINF(y)) {
        if (d.d128_signFlag(x) == d.d128_signFlag(y)) return EQ;
        return if (d.d128_signFlag(x)) LT else GT;
    }
    if (d.d128_isINF(x)) return if (d.d128_signFlag(x)) LT else GT;
    return if (d.d128_signFlag(y)) GT else LT;
}

// MARK: - Tri-state cores

pub fn comparePartialQuiet754(x: D128, y: D128) Comparison754 {
    if (d.bothFinite(x, y)) return compareFinFin(x, y);
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) return UNORDERED;
    return compareNonFinite(x, y);
}

pub fn comparePartialSignaling754(x: D128, y: D128) Comparison754 {
    if (d.bothFinite(x, y)) return compareFinFin(x, y);
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        ctx_mod.signalInvalidCompare_quiet();
        return UNORDERED;
    }
    return compareNonFinite(x, y);
}

pub fn comparePartialQuiet754_ctx(x: D128, y: D128, ctx: *Context) Comparison754 {
    if (d.bothFinite(x, y)) return compareFinFin(x, y);
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        if (d.d128_isSNAN(x) or d.d128_isSNAN(y)) {
            _ = ctx_mod.ctxSignalInvalidOperation_ctxnull(ctx, .SNAN_OPERAND, d.D128_QNAN0);
        }
        return UNORDERED;
    }
    return compareNonFinite(x, y);
}

pub fn comparePartialSignaling754_ctx(x: D128, y: D128, ctx: *Context) Comparison754 {
    if (d.bothFinite(x, y)) return compareFinFin(x, y);
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        const cause: InvalidCause = if (d.d128_isSNAN(x) or d.d128_isSNAN(y)) .SNAN_OPERAND else .NAN_OPERAND;
        _ = ctx_mod.ctxSignalInvalidOperation_ctxnull(ctx, cause, d.D128_QNAN0);
        return UNORDERED;
    }
    return compareNonFinite(x, y);
}

// MARK: - Public Int boundary (CMP754_* codes)

pub fn d128_comparePartial(x: D128, y: D128) i64 {
    return comparePartialQuiet754(x, y);
}
pub fn d128_comparePartialSignaling(x: D128, y: D128) i64 {
    return comparePartialSignaling754(x, y);
}
pub fn d128_comparePartial_ctx(x: D128, y: D128, ctx: *Context) i64 {
    return comparePartialQuiet754_ctx(x, y, ctx);
}
pub fn d128_comparePartialSignaling_ctx(x: D128, y: D128, ctx: *Context) i64 {
    return comparePartialSignaling754_ctx(x, y, ctx);
}

// MARK: - Predicate families (generated over the tri-state cores)

// Each predicate maps a Comparison754 to a bool. The four cores (quiet/signaling
// × no-ctx/ctx) each get the full set of 12 (quiet order) + the signaling order
// as named in the header.

fn isEq(r: Comparison754) bool {
    return r == EQ;
}
fn isNe(r: Comparison754) bool {
    return r != EQ;
}
fn isLt(r: Comparison754) bool {
    return r == LT;
}
fn isLe(r: Comparison754) bool {
    return (r == LT) or (r == EQ);
}
fn isGt(r: Comparison754) bool {
    return r == GT;
}
fn isGe(r: Comparison754) bool {
    return (r == GT) or (r == EQ);
}
fn isUnord(r: Comparison754) bool {
    return r == UNORDERED;
}
fn isOrd(r: Comparison754) bool {
    return r != UNORDERED;
}
fn isNg(r: Comparison754) bool {
    return r != GT;
}
fn isNl(r: Comparison754) bool {
    return r != LT;
}
fn isGu(r: Comparison754) bool {
    return (r == GT) or (r == UNORDERED);
}
fn isLu(r: Comparison754) bool {
    return (r == LT) or (r == UNORDERED);
}

// Quiet, no-ctx
pub fn d128_isEqual(x: D128, y: D128) bool {
    return isEq(comparePartialQuiet754(x, y));
}
pub fn d128_isNotEqual(x: D128, y: D128) bool {
    return isNe(comparePartialQuiet754(x, y));
}
pub fn d128_isLess(x: D128, y: D128) bool {
    return isLt(comparePartialQuiet754(x, y));
}
pub fn d128_isLessEqual(x: D128, y: D128) bool {
    return isLe(comparePartialQuiet754(x, y));
}
pub fn d128_isGreater(x: D128, y: D128) bool {
    return isGt(comparePartialQuiet754(x, y));
}
pub fn d128_isGreaterEqual(x: D128, y: D128) bool {
    return isGe(comparePartialQuiet754(x, y));
}
pub fn d128_isUnordered(x: D128, y: D128) bool {
    return isUnord(comparePartialQuiet754(x, y));
}
pub fn d128_isOrdered(x: D128, y: D128) bool {
    return isOrd(comparePartialQuiet754(x, y));
}
pub fn d128_isNotGreater(x: D128, y: D128) bool {
    return isNg(comparePartialQuiet754(x, y));
}
pub fn d128_isNotLess(x: D128, y: D128) bool {
    return isNl(comparePartialQuiet754(x, y));
}
pub fn d128_isGreaterUnordered(x: D128, y: D128) bool {
    return isGu(comparePartialQuiet754(x, y));
}
pub fn d128_isLessUnordered(x: D128, y: D128) bool {
    return isLu(comparePartialQuiet754(x, y));
}

// Quiet, ctx
pub fn d128_isEqual_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isEq(comparePartialQuiet754_ctx(x, y, ctx));
}
pub fn d128_isNotEqual_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isNe(comparePartialQuiet754_ctx(x, y, ctx));
}
pub fn d128_isLess_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isLt(comparePartialQuiet754_ctx(x, y, ctx));
}
pub fn d128_isLessEqual_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isLe(comparePartialQuiet754_ctx(x, y, ctx));
}
pub fn d128_isGreater_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isGt(comparePartialQuiet754_ctx(x, y, ctx));
}
pub fn d128_isGreaterEqual_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isGe(comparePartialQuiet754_ctx(x, y, ctx));
}
pub fn d128_isUnordered_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isUnord(comparePartialQuiet754_ctx(x, y, ctx));
}
pub fn d128_isOrdered_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isOrd(comparePartialQuiet754_ctx(x, y, ctx));
}
pub fn d128_isNotGreater_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isNg(comparePartialQuiet754_ctx(x, y, ctx));
}
pub fn d128_isNotLess_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isNl(comparePartialQuiet754_ctx(x, y, ctx));
}
pub fn d128_isGreaterUnordered_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isGu(comparePartialQuiet754_ctx(x, y, ctx));
}
pub fn d128_isLessUnordered_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isLu(comparePartialQuiet754_ctx(x, y, ctx));
}

// Signaling, no-ctx
pub fn d128_isEqualSignaling(x: D128, y: D128) bool {
    return isEq(comparePartialSignaling754(x, y));
}
pub fn d128_isNotEqualSignaling(x: D128, y: D128) bool {
    return isNe(comparePartialSignaling754(x, y));
}
pub fn d128_isLessSignaling(x: D128, y: D128) bool {
    return isLt(comparePartialSignaling754(x, y));
}
pub fn d128_isLessEqualSignaling(x: D128, y: D128) bool {
    return isLe(comparePartialSignaling754(x, y));
}
pub fn d128_isGreaterSignaling(x: D128, y: D128) bool {
    return isGt(comparePartialSignaling754(x, y));
}
pub fn d128_isGreaterEqualSignaling(x: D128, y: D128) bool {
    return isGe(comparePartialSignaling754(x, y));
}
pub fn d128_isUnorderedSignaling(x: D128, y: D128) bool {
    return isUnord(comparePartialSignaling754(x, y));
}
pub fn d128_isOrderedSignaling(x: D128, y: D128) bool {
    return isOrd(comparePartialSignaling754(x, y));
}
pub fn d128_isNotGreaterSignaling(x: D128, y: D128) bool {
    return isNg(comparePartialSignaling754(x, y));
}
pub fn d128_isNotLessSignaling(x: D128, y: D128) bool {
    return isNl(comparePartialSignaling754(x, y));
}
pub fn d128_isGreaterUnorderedSignaling(x: D128, y: D128) bool {
    return isGu(comparePartialSignaling754(x, y));
}
pub fn d128_isLessUnorderedSignaling(x: D128, y: D128) bool {
    return isLu(comparePartialSignaling754(x, y));
}

// Signaling, ctx
pub fn d128_isEqualSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isEq(comparePartialSignaling754_ctx(x, y, ctx));
}
pub fn d128_isNotEqualSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isNe(comparePartialSignaling754_ctx(x, y, ctx));
}
pub fn d128_isLessSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isLt(comparePartialSignaling754_ctx(x, y, ctx));
}
pub fn d128_isLessEqualSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isLe(comparePartialSignaling754_ctx(x, y, ctx));
}
pub fn d128_isGreaterSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isGt(comparePartialSignaling754_ctx(x, y, ctx));
}
pub fn d128_isGreaterEqualSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isGe(comparePartialSignaling754_ctx(x, y, ctx));
}
pub fn d128_isUnorderedSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isUnord(comparePartialSignaling754_ctx(x, y, ctx));
}
pub fn d128_isOrderedSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isOrd(comparePartialSignaling754_ctx(x, y, ctx));
}
pub fn d128_isNotGreaterSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isNg(comparePartialSignaling754_ctx(x, y, ctx));
}
pub fn d128_isNotLessSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isNl(comparePartialSignaling754_ctx(x, y, ctx));
}
pub fn d128_isGreaterUnorderedSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isGu(comparePartialSignaling754_ctx(x, y, ctx));
}
pub fn d128_isLessUnorderedSignaling_ctx(x: D128, y: D128, ctx: *Context) bool {
    return isLu(comparePartialSignaling754_ctx(x, y, ctx));
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "comparePartial orders finite values and cohorts equally" {
    const a = d.decimalFNZ_64x64(false, 0, 3, 0); // 3
    const b = d.decimalFNZ_64x64(false, 0, 5, 0); // 5
    try expectEqual(LT, comparePartialQuiet754(a, b));
    try expectEqual(GT, comparePartialQuiet754(b, a));
    // 1.0 vs 1.00 are numerically equal (cohorts).
    const c1 = d.decimalFNZ_64x64(false, -1, 10, 0); // 1.0
    const c2 = d.decimalFNZ_64x64(false, -2, 100, 0); // 1.00
    try expectEqual(EQ, comparePartialQuiet754(c1, c2));
    // signed zeros compare equal.
    try expectEqual(EQ, comparePartialQuiet754(d.d128_zero(false, 0), d.d128_zero(true, 5)));
}

test "NaN is unordered; infinities order" {
    try expectEqual(UNORDERED, comparePartialQuiet754(d.D128_QNAN0, d.decimalFNZ_64x64(false, 0, 1, 0)));
    try expectEqual(LT, comparePartialQuiet754(d.D128_NEG_INFINITY, d.D128_POS_INFINITY));
    try expectEqual(GT, comparePartialQuiet754(d.D128_POS_INFINITY, d.decimalFNZ_64x64(false, 0, 1, 0)));
    try expect(d.d128_isNegative(d.D128_NEG_INFINITY));
}

test "signaling compare flags on sNaN via ctx" {
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    const snan = d.d128_nan_64x64(false, true, 0, 0);
    _ = comparePartialSignaling754_ctx(snan, d.decimalFNZ_64x64(false, 0, 1, 0), &ctx);
    try expect(ctx.isSet(.INVALID_OPERATION));
}

test "predicate family sanity" {
    const a = d.decimalFNZ_64x64(false, 0, 3, 0);
    const b = d.decimalFNZ_64x64(false, 0, 5, 0);
    try expect(d128_isLess(a, b) and d128_isLessEqual(a, b) and d128_isNotEqual(a, b));
    try expect(!d128_isGreater(a, b) and d128_isNotGreater(a, b));
    try expect(d128_isUnordered(d.D128_QNAN0, a) and d128_isLessUnordered(d.D128_QNAN0, a));
}
