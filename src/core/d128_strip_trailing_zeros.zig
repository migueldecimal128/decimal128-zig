// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! stripTrailingZeros, an extended operation: removes up to maxToStrip trailing decimal
//! zeros from a finite value's coefficient and raises its exponent by the same count,
//! capped by the upward exponent room. The numeric value is unchanged; only the cohort
//! representation differs. sqrt uses it for its GDAS ideal-exponent reduction.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const strip_s128sc_128 = @import("../primitive/u128_strip.zig").strip_s128sc_128;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}

/// Returns this value with up to `maxToStrip` trailing decimal zeros
/// removed from the coefficient, increasing `qExp` by the same count.
/// The numeric value is unchanged.
///
/// Non-finite values: infinities are returned unchanged; NaNs propagate
/// (with sNaN quieted -- no flag raised under Quiet).
/// Zeros collapse to the canonical zero with `qExp = 0`.
///
/// - Parameter maxToStrip: Upper bound on zeros to remove. Defaults
///   to 99 which effectively means "strip all available".
pub fn d128_stripTrailingZeros(x: D128, maxToStrip: i64) D128 {
    return stripTrailingZerosImpl(x, maxToStrip, null);
}

pub fn d128_stripTrailingZeros_ctx(x: D128, maxToStrip: i64, ctx: *Context) D128 {
    return stripTrailingZerosImpl(x, maxToStrip, ctx);
}

/// Shared implementation. `ctx == nil` for Quiet, non-nil for ctx-aware.
fn stripTrailingZerosImpl(x: D128, maxToStrip: i64, ctxnull: ?*Context) D128 {
    _ = ctxnull;
    if (d.d128_isNaN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(null, x); // propagate, sNaN quieted, no flag
    }
    if (d.d128_isInfinite(x)) {
        return x;
    }
    if (d.d128_isZero(x)) {
        return d.d128_zero(d.d128_signFlag(x), 0);
    }
    if (maxToStrip <= 0) {
        return x;
    }
    const xQ = d.d128_qExp(x);
    const effectiveMax = imin(maxToStrip, 6111 - xQ);
    if (effectiveMax <= 0) {
        return x;
    }
    const ss = strip_s128sc_128(x.ubdLo64, d.d128_hi49(x), effectiveMax);
    if (ss.stripCount == 0) {
        return x;
    }
    return d.decimalFNZ_64x64(d.d128_signFlag(x), xQ + ss.stripCount, ss.strippedDw0, ss.strippedDw1);
}
