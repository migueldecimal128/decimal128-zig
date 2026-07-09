//! nextUp / nextDown: the adjacent representable value one ulp away.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const finalize = @import("finalize.zig");
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const tables = @import("../primitive/primitive_tables.zig");
const arith = @import("../primitive/u128_arith.zig");
const verify = @import("../verify.zig").verify;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}

fn nextFnzAwayFromZero(x: D128) D128 {
    verify(d.d128_isFNZ(x), "");
    const signX = d.d128_signFlag(x);
    var qExp = d.d128_qExp(x);
    var coeff = d.d128_u128(x);

    const headroom = imin(34 - d.d128_digitLen(x), qExp + 6176);
    if (headroom > 0) {
        coeff = mulPow10_128_128(coeff.dw0(), coeff.dw1(), headroom);
        qExp -= headroom;
    }

    coeff = arith.add_128_128x128(coeff.dw0(), coeff.dw1(), 1, 0);

    if (tables.cmp_int_128x128_pow10(coeff.dw0(), coeff.dw1(), 34) == 0) {
        coeff = arith.fromLoHi_128_64x64(tables.pow10_128_dw0(33), tables.pow10_128_dw1(33));
        qExp += 1;
        if (qExp > 6111) {
            return d.d128_infinity(signX);
        }
    }
    return d.decimalFNZ_128(signX, qExp, coeff);
}

fn nextFnzTowardZero(x: D128) D128 {
    verify(d.d128_isFNZ(x), "");
    const signX = d.d128_signFlag(x);
    var qExp = d.d128_qExp(x);
    var coeff = d.d128_u128(x);

    const headroom = imin(34 - d.d128_digitLen(x), qExp + 6176);
    if (headroom > 0) {
        coeff = mulPow10_128_128(coeff.dw0(), coeff.dw1(), headroom);
        qExp -= headroom;
    }

    if ((tables.cmp_int_128x128_pow10(coeff.dw0(), coeff.dw1(), 33) == 0) and (qExp > -6176)) {
        coeff = arith.fromLoHi_128_64x64(tables.pow10_128_dw0(34), tables.pow10_128_dw1(34));
        qExp -= 1;
    }
    coeff = arith.sub_128_128x128(coeff.dw0(), coeff.dw1(), 1, 0);
    if (arith.isZero_bool_128(coeff.dw0(), coeff.dw1())) {
        return d.d128_zero(signX, qExp);
    }
    return d.decimalFNZ_128(signX, qExp, coeff);
}

fn nextUpOrDown_ctxnull(x: D128, isUp: bool, ctxnull: ?*Context) D128 {
    const signX = d.d128_signFlag(x);
    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            return finalize.minFiniteMagnitude(!isUp);
        }
        if (signX == isUp) {
            return nextFnzTowardZero(x);
        }
        return nextFnzAwayFromZero(x);
    }
    if (d.d128_isINF(x)) {
        if (signX == isUp) {
            return finalize.maxFiniteMagnitude(signX);
        }
        return x;
    }
    verify(d.d128_isNAN(x), "");
    if (d.d128_isQNAN(x)) {
        return x;
    }
    if (ctxnull) |c| {
        return ctx_mod.ctxSignalSNanOperandFound_ctxnull(c, x);
    }
    return ctx_mod.signalSNanOperandFound_quiet(x);
}

pub fn d128_nextUp_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return nextUpOrDown_ctxnull(x, true, ctxnull);
}
pub fn d128_nextDown_ctxnull(x: D128, ctxnull: ?*Context) D128 {
    return nextUpOrDown_ctxnull(x, false, ctxnull);
}

// MARK: - Tests

const expect = std.testing.expect;

test "nextUp / nextDown step one ulp" {
    // nextUp(1) = 1 + 1e-33 (full precision), one ulp above.
    const one = d.decimalFNZ_64x64(false, 0, 1, 0);
    const up = d128_nextUp_ctxnull(one, null);
    try expect(d.d128_digitLen(up) == 34 and d.d128_qExp(up) == -33);
    // nextDown(nextUp(1)) == 1 (round-trips at full precision back to 10^33 form).
    const back = d128_nextDown_ctxnull(up, null);
    try expect(d.d128_u128(back).v == std.math.pow(u128, 10, 33) and d.d128_qExp(back) == -33);
    // nextUp(+0) = smallest positive subnormal (minFinite).
    const tiny = d128_nextUp_ctxnull(d.d128_zero(false, 0), null);
    try expect(!d.d128_isNegative(tiny) and d.d128_qExp(tiny) == -6176 and d.d128_u128(tiny).v == 1);
    // nextUp(+Infinity) = +Infinity.
    try expect(d.d128_isINF(d128_nextUp_ctxnull(d.D128_POS_INFINITY, null)));
    // nextUp(-Infinity) = -maxFinite.
    const fromNegInf = d128_nextUp_ctxnull(d.D128_NEG_INFINITY, null);
    try expect(d.d128_isNegative(fromNegInf) and d.d128_isFIN(fromNegInf));
}
