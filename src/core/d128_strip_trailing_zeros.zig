//! d128_stripTrailingZeros: remove up to maxToStrip trailing zero digits from a
//! finite value (raising its exponent, numerically unchanged), capped by the
//! upward exponent room. Used by sqrt's GDAS ideal-exponent reduction.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const strip_s128sc_128 = @import("../primitive/u128_strip.zig").strip_s128sc_128;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}

fn stripTrailingZerosImpl(x: D128, maxToStrip: i64, ctxnull: ?*Context) D128 {
    _ = ctxnull;
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(null, x); // propagate, sNaN quieted, no flag
    }
    if (d.d128_isINF(x)) {
        return x;
    }
    if (d.d128_isZER(x)) {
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

pub fn d128_stripTrailingZeros(x: D128, maxToStrip: i64) D128 {
    return stripTrailingZerosImpl(x, maxToStrip, null);
}

pub fn d128_stripTrailingZeros_ctx(x: D128, maxToStrip: i64, ctx: *Context) D128 {
    return stripTrailingZerosImpl(x, maxToStrip, ctx);
}

const expect = std.testing.expect;

test "strip trailing zeros raises exponent" {
    // 12300 with maxToStrip large → 123 at qExp +2.
    const x = d.decimalFNZ_64x64(false, 0, 12300, 0);
    const r = d128_stripTrailingZeros(x, 10);
    try expect(d.d128_u128(r).v == 123 and d.d128_qExp(r) == 2);
    // No trailing zeros: unchanged.
    const y = d.decimalFNZ_64x64(false, 0, 45, 0);
    try expect(d.d128_bitwiseEQ(d128_stripTrailingZeros(y, 5), y));
    // maxToStrip caps the count.
    const z = d128_stripTrailingZeros(d.decimalFNZ_64x64(false, 0, 12000, 0), 1);
    try expect(d.d128_u128(z).v == 1200 and d.d128_qExp(z) == 1);
}
