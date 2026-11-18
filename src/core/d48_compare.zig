//! Magnitude comparison over D48. Returns −1/0/+1.
//!
//! One deliberate difference from d38_cmpMag: D38 aligns by multiplying the
//! larger-exponent coefficient up, which needs the exponent gap to fit the wide
//! type. D48 first compares scientific exponents (exact for nonzero values), so
//! any gap is safe; alignment then needs at most 47 extra digits.

const std = @import("std");
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const u320m = @import("../primitive/u320.zig");
const mulm = @import("../primitive/u320_mul.zig");

/// Magnitude comparison over D48: -1 / 0 / +1.
///
/// One deliberate difference from d38_cmpMag: D38 aligns by multiplying the
/// larger-exponent coefficient up, which needs the exponent gap to fit the wide
/// type. D48 first compares scientific
/// exponents (exact for nonzero values), so any gap is safe; alignment then
/// needs at most 47 extra digits.
pub fn d48_cmpMag(x: D48, y: D48) i64 {
    const xZero = d48mod.d48_isZero(x);
    const yZero = d48mod.d48_isZero(y);
    if (xZero or yZero) {
        return @as(i64, @intFromBool(!xZero)) - @as(i64, @intFromBool(!yZero));
    }
    const xs = d48mod.d48_sciExp(x);
    const ys = d48mod.d48_sciExp(y);
    if (xs != ys) {
        return if (xs > ys) 1 else -1;
    }
    // Same leading-digit position: |qDelta| = |digitLen difference| <= 47.
    const qDelta = d48mod.d48_qExp(x) - d48mod.d48_qExp(y);
    if (qDelta >= 0) {
        return u320m.cmp_int_320x320(mulm.mulPow10_320(d48mod.d48_u320(x), qDelta), d48mod.d48_u320(y));
    }
    return u320m.cmp_int_320x320(d48mod.d48_u320(x), mulm.mulPow10_320(d48mod.d48_u320(y), -qDelta));
}
