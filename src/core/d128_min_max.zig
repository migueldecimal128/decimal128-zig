//! The IEEE 754 minimum/maximum family (8 ops × quiet/ctx), encoded over three
//! op bits: MAX, MAG (magnitude), NUM (NaN-as-missing-operand).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const cmpMagFnzFnz = @import("d128_arith_compare.zig").cmpMagFnzFnz;
const d128_compareTotal = @import("d128_total_order.zig").d128_compareTotal;
const verify = @import("../verify.zig").verify;

const MM_MAX: i64 = 1;
const MM_MAG: i64 = 2;
const MM_NUM: i64 = 4;

const MM_minOp: i64 = 0;
const MM_maxOp: i64 = MM_MAX;
const MM_minMagOp: i64 = MM_MAG;
const MM_maxMagOp: i64 = MM_MAX | MM_MAG;
const MM_minNumOp: i64 = MM_NUM;
const MM_maxNumOp: i64 = MM_MAX | MM_NUM;
const MM_minMagNumOp: i64 = MM_MAG | MM_NUM;
const MM_maxMagNumOp: i64 = MM_MAX | MM_MAG | MM_NUM;

pub fn d128_minimum(x: D128, y: D128) D128 {
    return minMaxImpl(x, y, MM_minOp);
}
pub fn d128_maximum(x: D128, y: D128) D128 {
    return minMaxImpl(x, y, MM_maxOp);
}
pub fn d128_minimumNumber(x: D128, y: D128) D128 {
    return minMaxImpl(x, y, MM_minNumOp);
}
pub fn d128_maximumNumber(x: D128, y: D128) D128 {
    return minMaxImpl(x, y, MM_maxNumOp);
}
pub fn d128_minimumMagnitude(x: D128, y: D128) D128 {
    return minMaxImpl(x, y, MM_minMagOp);
}
pub fn d128_maximumMagnitude(x: D128, y: D128) D128 {
    return minMaxImpl(x, y, MM_maxMagOp);
}
pub fn d128_minimumMagnitudeNumber(x: D128, y: D128) D128 {
    return minMaxImpl(x, y, MM_minMagNumOp);
}
pub fn d128_maximumMagnitudeNumber(x: D128, y: D128) D128 {
    return minMaxImpl(x, y, MM_maxMagNumOp);
}

fn minMaxImpl(x: D128, y: D128, op: i64) D128 {
    if (!d.d128_isNAN(x) and !d.d128_isNAN(y)) {
        return minMaxNonNaN(x, y, op);
    }
    return minMaxNaN(x, y, op);
}

fn minMaxNonNaN(x: D128, y: D128, op: i64) D128 {
    var cmp: i64 = undefined;
    if ((op & MM_MAG) != 0) {
        cmp = compareNumericMagnitude(x, y);
    } else {
        cmp = compareNumericSigned(x, y);
    }
    if (cmp == 0) {
        cmp = d128_compareTotal(x, y);
    }
    const pickX = (cmp >= 0) == ((op & MM_MAX) != 0);
    return if (pickX) x else y;
}

fn minMaxNaN(x: D128, y: D128, op: i64) D128 {
    verify(d.d128_isNAN(x) or d.d128_isNAN(y), "");
    if ((op & MM_NUM) != 0) {
        if (!d.d128_isNAN(x)) {
            if (d.d128_isSNAN(y)) {
                ctx_mod.signalInvalidCompare_quiet();
            }
            return x;
        }
        if (!d.d128_isNAN(y)) {
            if (d.d128_isSNAN(x)) {
                ctx_mod.signalInvalidCompare_quiet();
            }
            return y;
        }
    }
    return propagateNAN(x, y);
}

fn propagateNAN(x: D128, y: D128) D128 {
    verify(d.d128_isNAN(x) or d.d128_isNAN(y), "");
    if (d.d128_isSNAN(x)) {
        return d.d128_quieted(x);
    }
    if (d.d128_isSNAN(y)) {
        return d.d128_quieted(y);
    }
    if (d.d128_isNAN(x)) {
        return d.d128_quieted(x);
    }
    return d.d128_quieted(y);
}

fn compareNumericSigned(x: D128, y: D128) i64 {
    verify(!d.d128_isNAN(x) and !d.d128_isNAN(y), "");
    if (d.bothFinite(x, y)) {
        if (d.d128_isZER(x) and d.d128_isZER(y)) {
            return 0;
        }
        if (d.d128_isZER(x)) {
            return if (d.d128_signFlag(y)) 1 else -1;
        }
        if (d.d128_isZER(y)) {
            return if (d.d128_signFlag(x)) -1 else 1;
        }
        const xSignFlag = d.d128_signFlag(x);
        if (xSignFlag != d.d128_signFlag(y)) {
            return if (xSignFlag) -1 else 1;
        }
        const cmpMag = cmpMagFnzFnz(x, y);
        return if (xSignFlag) -cmpMag else cmpMag;
    }
    if (d.d128_isINF(x) and d.d128_isINF(y)) {
        if (d.d128_signFlag(x) == d.d128_signFlag(y)) {
            return 0;
        }
        return if (d.d128_signFlag(x)) -1 else 1;
    }
    if (d.d128_isINF(x)) {
        return if (d.d128_signFlag(x)) -1 else 1;
    }
    return if (d.d128_signFlag(y)) 1 else -1;
}

fn compareNumericMagnitude(x: D128, y: D128) i64 {
    verify(!d.d128_isNAN(x) and !d.d128_isNAN(y), "");
    if (d.d128_isFNZ(x) and d.d128_isFNZ(y)) {
        return cmpMagFnzFnz(x, y);
    }
    const xInf: i64 = if (d.d128_isINF(x)) 1 else 0;
    const yInf: i64 = if (d.d128_isINF(y)) 1 else 0;
    const xZer: i64 = if (d.d128_isZER(x)) 1 else 0;
    const yZer: i64 = if (d.d128_isZER(y)) 1 else 0;
    return (xInf - yInf) | (yZer - xZer);
}

// MARK: - ctx variants: record invalidOperation on a signaling-NaN input.

fn signalIfSNan(x: D128, y: D128, ctx: *Context) void {
    if (d.d128_isSNAN(x) or d.d128_isSNAN(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
}

pub fn d128_minimum_ctx(x: D128, y: D128, ctx: *Context) D128 {
    signalIfSNan(x, y, ctx);
    return d128_minimum(x, y);
}
pub fn d128_maximum_ctx(x: D128, y: D128, ctx: *Context) D128 {
    signalIfSNan(x, y, ctx);
    return d128_maximum(x, y);
}
pub fn d128_minimumNumber_ctx(x: D128, y: D128, ctx: *Context) D128 {
    signalIfSNan(x, y, ctx);
    return d128_minimumNumber(x, y);
}
pub fn d128_maximumNumber_ctx(x: D128, y: D128, ctx: *Context) D128 {
    signalIfSNan(x, y, ctx);
    return d128_maximumNumber(x, y);
}
pub fn d128_minimumMagnitude_ctx(x: D128, y: D128, ctx: *Context) D128 {
    signalIfSNan(x, y, ctx);
    return d128_minimumMagnitude(x, y);
}
pub fn d128_maximumMagnitude_ctx(x: D128, y: D128, ctx: *Context) D128 {
    signalIfSNan(x, y, ctx);
    return d128_maximumMagnitude(x, y);
}
pub fn d128_minimumMagnitudeNumber_ctx(x: D128, y: D128, ctx: *Context) D128 {
    signalIfSNan(x, y, ctx);
    return d128_minimumMagnitudeNumber(x, y);
}
pub fn d128_maximumMagnitudeNumber_ctx(x: D128, y: D128, ctx: *Context) D128 {
    signalIfSNan(x, y, ctx);
    return d128_maximumMagnitudeNumber(x, y);
}

// MARK: - Tests

const expect = std.testing.expect;

// minimum / maximum / minimumMagnitude / maximumMagnitude, the Number variants'
// NaN-skipping, the sNaN → Invalid flag, and the cohort tie-break by total order
// are all reconciled by the shared Rosetta corpus (dectest dqMin / dqMax /
// dqMinMag / dqMaxMag + native minmax). No standalone tuples here.
