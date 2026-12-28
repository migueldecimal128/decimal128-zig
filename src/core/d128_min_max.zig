// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 Section 5.3.1 minimum / maximum operations. Eight variants from three
//! orthogonal axes:
//!   - min vs max
//!   - numeric vs not (numeric: NaN treated as missing operand)
//!   - magnitude vs not (compare |x| vs |y|; numeric value used to break ties)
//! On magnitude ties, the numeric-value comparison determines the result (e.g.
//! minimumMagnitude(-3, +3) returns -3). On numeric-value ties between distinct cohorts
//! or signed zeros, totalOrder breaks the tie. These quiet forms raise no flags, even on
//! a signaling NaN; the _ctx forms in D128CtxMinMax add flag observability.
//!
//! In Zig: the eight ops are encoded over three op bits: MAX, MAG (magnitude) and NUM
//! (NaN as missing operand).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const cmpMagFnzFnz = @import("d128_arith_compare.zig").cmpMagFnzFnz;
const d128_cmpTotal = @import("d128_total_order.zig").d128_cmpTotal;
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
    if (!d.d128_isNaN(x) and !d.d128_isNaN(y)) {
        return minMaxNonNaN(x, y, op);
    }
    return minMaxNaN(x, y, op);
}

fn minMaxNonNaN(x: D128, y: D128, op: i64) D128 {
    var cmp: i64 = undefined;
    if ((op & MM_MAG) != 0) {
        cmp = cmpNumericMagnitude(x, y);
    } else {
        cmp = cmpNumericSigned(x, y);
    }
    if (cmp == 0) {
        cmp = d128_cmpTotal(x, y);
    }
    const pickX = (cmp >= 0) == ((op & MM_MAX) != 0);
    return if (pickX) x else y;
}

fn minMaxNaN(x: D128, y: D128, op: i64) D128 {
    verify(d.d128_isNaN(x) or d.d128_isNaN(y), "");
    if ((op & MM_NUM) != 0) {
        if (!d.d128_isNaN(x)) {
            if (d.d128_isSignaling(y)) {
                ctx_mod.signalInvalidCmp754_quiet();
            }
            return x;
        }
        if (!d.d128_isNaN(y)) {
            if (d.d128_isSignaling(x)) {
                ctx_mod.signalInvalidCmp754_quiet();
            }
            return y;
        }
    }
    return propagateNAN(x, y);
}

fn propagateNAN(x: D128, y: D128) D128 {
    verify(d.d128_isNaN(x) or d.d128_isNaN(y), "");
    if (d.d128_isSignaling(x)) {
        return d.d128_quieted(x);
    }
    if (d.d128_isSignaling(y)) {
        return d.d128_quieted(y);
    }
    if (d.d128_isNaN(x)) {
        return d.d128_quieted(x);
    }
    return d.d128_quieted(y);
}

/// Signed numeric compare for min/max. Returns -1/0/1. Assumes no NaN.
/// Treats +0 == -0. Cohort differences yield 0.
fn cmpNumericSigned(x: D128, y: D128) i64 {
    verify(!d.d128_isNaN(x) and !d.d128_isNaN(y), "");
    if (d.d128_bothFinite(x, y)) {
        if (d.d128_isZero(x) and d.d128_isZero(y)) {
            return 0;
        }
        if (d.d128_isZero(x)) {
            return if (d.d128_signFlag(y)) 1 else -1;
        }
        if (d.d128_isZero(y)) {
            return if (d.d128_signFlag(x)) -1 else 1;
        }
        const xSignFlag = d.d128_signFlag(x);
        if (xSignFlag != d.d128_signFlag(y)) {
            return if (xSignFlag) -1 else 1;
        }
        const cmpMag = cmpMagFnzFnz(x, y);
        return if (xSignFlag) -cmpMag else cmpMag;
    }
    if (d.d128_isInfinite(x) and d.d128_isInfinite(y)) {
        if (d.d128_signFlag(x) == d.d128_signFlag(y)) {
            return 0;
        }
        return if (d.d128_signFlag(x)) -1 else 1;
    }
    if (d.d128_isInfinite(x)) {
        return if (d.d128_signFlag(x)) -1 else 1;
    }
    return if (d.d128_signFlag(y)) 1 else -1;
}

/// Unsigned magnitude compare for min/max. Returns -1/0/1. Assumes no NaN.
fn cmpNumericMagnitude(x: D128, y: D128) i64 {
    verify(!d.d128_isNaN(x) and !d.d128_isNaN(y), "");
    if (d.d128_isFiniteNonzero(x) and d.d128_isFiniteNonzero(y)) {
        return cmpMagFnzFnz(x, y);
    }
    const xInf: i64 = if (d.d128_isInfinite(x)) 1 else 0;
    const yInf: i64 = if (d.d128_isInfinite(y)) 1 else 0;
    const xZer: i64 = if (d.d128_isZero(x)) 1 else 0;
    const yZer: i64 = if (d.d128_isZero(y)) 1 else 0;
    return (xInf - yInf) | (yZer - xZer);
}
