//! W96 slow paths for exp / exp10 / ln / log10 / pow (D48ZigPrototypeWorkOrder.md
//! Phase 6b): taken only when the D48 result is too close to a rounding boundary.
//! Plain series at 96 digits; speed is not a goal (native u640 division).
//!   exp:   n = round(x/ln10), r = x − n·ln10, Taylor on r/256, 8 squarings, ×10^n
//!   exp10: n = round(x), exp((x − n)·ln10) ×10^n
//!   ln:    one correction from the D48 value y: t = x·e^−y − 1, ln x = y + t − t²/2
//!   log10: ln / ln10;  pow: exp(y · ln x)
//! Error bounds (units of the W96 result's last digit) are below; the transc_vectors
//! test measures the actual errors against 130-digit truth.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const w96 = @import("w96.zig");
const W96 = w96.W96;
const n320 = @import("../primitive/u320_native.zig");
const recip320 = @import("../primitive/div_pow10_recipmul320.zig");
const residue = @import("../primitive/residue.zig");

/// ln(10) rounded to 96 digits (gen_transc_vectors.py).
pub const LN10 = W96{ .sign = false, .qExp = -95, .coeff = 230258509299404568401799145468436420760110148862877297603332790096757260967735248023599720508960 };
const ONE = W96{ .sign = false, .qExp = 0, .coeff = 1 };

/// Nearest integer, ties away from zero; |x| < 2^62.
fn roundToInt(x: W96) i64 {
    if (x.coeff == 0) return 0;
    var mag: i64 = undefined;
    if (x.qExp >= 0) {
        mag = @intCast(x.coeff * n320.pow10_320(x.qExp));
    } else if (x.qExp < -96) {
        mag = 0;
    } else {
        const qr = recip320.divPow10_q320res_320_recipmul(x.coeff, -x.qExp);
        mag = @intCast(qr.quot);
        if (qr.residue >= residue.RESIDUE_HALF) mag += 1;
    }
    return if (x.sign) -mag else mag;
}

/// e^r for |r| <= ~1.2: Taylor series of r/256, then 8 squarings.
fn expCore(r: W96) W96 {
    const rp = w96.div(r, w96.fromInt(256));
    var sum = ONE;
    var term = ONE;
    var j: i64 = 1;
    while (j < 80) : (j += 1) {
        term = w96.div(w96.mul(term, rp), w96.fromInt(j));
        if ((term.coeff == 0) or (w96.sciExp(term) < -100)) break;
        sum = w96.add(sum, term);
    }
    var i: usize = 0;
    while (i < 8) : (i += 1) sum = w96.square(sum);
    return sum;
}

pub fn expW96(x: W96) W96 {
    const n = roundToInt(w96.div(x, LN10));
    const r = w96.sub(x, w96.mul(w96.fromInt(n), LN10));
    var e = expCore(r);
    e.qExp += n;
    return e;
}

pub fn exp10W96(x: D128) W96 {
    const xw = w96.fromD128(x);
    const n = roundToInt(xw);
    var e = expCore(w96.mul(w96.sub(xw, w96.fromInt(n)), LN10));
    e.qExp += n;
    return e;
}

/// True when ln x is summed directly as a series in z = x − 1 (|z| < 10^−3).
pub fn lnNearOne(x: D128) bool {
    const z = w96.sub(w96.fromD128(x), ONE);
    return (z.coeff != 0) and (w96.sciExp(z) < -3);
}

/// ln x. Near 1 (|z| < 10^−3, z = x − 1 exact): z − z²/2 + z³/3 − …, accurate
/// relative to the result however small it is. Elsewhere one correction from the
/// D48 value y ≈ ln x: t = x·e^−y − 1 (|t| ~ 1e−44), ln(1+t) = t − t²/2, accurate to
/// ~1e−91 absolute.
pub fn lnW96(x: D128, y: D48) W96 {
    if (lnNearOne(x)) {
        const z = w96.sub(w96.fromD128(x), ONE);
        var sum = z;
        var power = z;
        var k: i64 = 2;
        while (k < 200) : (k += 1) {
            power = w96.mul(power, z);
            const term = w96.div(power, w96.fromInt(if ((k & 1) == 0) -k else k));
            if (w96.sciExp(term) < w96.sciExp(sum) - 100) break;
            sum = w96.add(sum, term);
        }
        return sum;
    }
    const yw = w96.fromD48(y);
    const t = w96.sub(w96.mul(w96.fromD128(x), expW96(w96.negated(yw))), ONE);
    return w96.add(yw, w96.sub(t, w96.div(w96.square(t), w96.fromInt(2))));
}

pub fn log10W96(x: D128, lnx: D48) W96 {
    return w96.div(lnW96(x, lnx), LN10);
}

/// y · ln x, the exponent of pow's slow path.
pub fn powExponentW96(x: D128, y: D128, lnx: D48) W96 {
    return w96.mul(w96.fromD128(y), lnW96(x, lnx));
}

pub fn powW96(x: D128, y: D128, lnx: D48) W96 {
    return expW96(powExponentW96(x, y, lnx));
}

fn pow10Clamped(k: i64) u320 {
    return n320.pow10_320(@max(0, @min(95, k)));
}

/// exp / exp10: LN10's 96-digit error times |n| <= 6200 (~1.6e−91 absolute in r),
/// the series and the 2^8 squaring amplification (~1e−92): < 2e−91 relative,
/// < 2·10^5 units. ×50 slack.
pub const E_EXP_W96: u320 = 10_000_000;

/// ln / log10: near 1 the series is accurate relative to the result (< 100
/// units, ×100 slack); elsewhere the absolute error is ~1e−91 (from e^−y), i.e.
/// 10^(4 − sciExp(result)) units, ×10^4 slack.
pub fn lnBoundW96(x: D128, result: W96) u320 {
    if (lnNearOne(x)) return 10_000;
    return pow10Clamped(8 - w96.sciExp(result));
}

/// pow: |y|·(ln x's ~1e−91 absolute error) + exp's error, relative to the result.
pub fn powBoundW96(y: D128) u320 {
    return pow10Clamped(7 + @max(0, d.d128_sciExp(y) + 1));
}
