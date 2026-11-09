//! D48 decision helpers (D48SwiftWorkOrder.md Phase 0, §6.8 of
//! D48ZigPrototypeWorkOrder.md): the rounding-boundary test that gates the exact
//! rules, the exact-result emitter, and the tiny-argument rule. There is no slow
//! path: an ambiguous D48 result that no exact rule decides is rounded as is
//! (the documented 1-ulp gap, §6.8 #1).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const finalize = @import("finalize.zig");
const U128 = @import("../primitive/u128.zig").U128;
const n320 = @import("../primitive/u320_native.zig");
const recip320 = @import("../primitive/div_pow10_recipmul320.zig");

/// True if a value R = coeff·10^qExp, known only to within ±e units of its last
/// digit, could round differently into decimal128 than R itself: the digits that
/// rounding drops (to 34 digits, or further in the subnormal range) lie within e
/// of 0, of half a unit, or of a whole unit. e == 0 means R is exact.
pub fn ambiguous(coeff: u320, qExp: i64, e: u320) bool {
    if ((coeff == 0) or (e == 0)) return false;
    const len = n320.digitLen_320(coeff);
    var drop = len - 34;
    if (qExp + drop < -6176) drop = -6176 - qExp;
    if (drop <= 0) return true; // R is representable, the true value is not
    if (drop > 96) return coeff <= e; // far below half a unit unless ~0
    const unit = n320.pow10_320(drop);
    const tail = coeff - recip320.divPow10_q320res_320_recipmul(coeff, drop).quot * unit;
    const half = unit / 2;
    const toHalf = if (tail > half) tail - half else half - tail;
    return (tail <= e) or (unit - tail <= e) or (toHalf <= e);
}

/// Emit an exact result c·10^q (c with trailing zeros stripped) at the exponent
/// closest to `preferred`: pad zeros toward it, at most to 34 digits and not below
/// Etiny (IEEE 754-2019 §5.2 / the D128 ops' preferred-exponent rule).
pub fn exactWithPreferred(sign: bool, cIn: u128, qIn: i64, preferred: i64, rounding: Round, ctxnull: ?*Context) D128 {
    var c = cIn;
    var q = qIn;
    if (preferred < q) {
        const len: i64 = n320.digitLen_320(c);
        var pad = @min(q - preferred, 34 - len);
        if (q > -6176) pad = @min(pad, q + 6176) else pad = 0;
        if (pad > 0) {
            c *= @intCast(n320.pow10_320(pad));
            q -= pad;
        }
    }
    return finalize.finalize_128_ctxnull(sign, q, U128{ .v = c }, residue.RESIDUE_EXACT, rounding, ctxnull);
}

/// Signal Inexact on a result whose D48 value happened to land on a decimal128
/// point although the true value is not exact (its tail fell below 48 digits).
pub fn forceInexact(dd: D128, ctxnull: ?*Context) D128 {
    if (ctxnull) |c| return ctx_mod.ctxSignalInexact_ctxnull(c, dd);
    return dd;
}

/// The tiny-argument rule: e^u for sciExp(u) < TINY_SCI_EXP is decided by u's
/// sign (onePlusTiny). exp10 and pow test their base-10 argument against
/// TINY_SCI_EXP − 1 (u·ln10, ln10 < 10).
///
/// onePlusTiny is the correct rounding of e^u = 1 + u + u²/2 + … exactly when
/// −5·10^−35 < u < 5·10^−34 (below one the grid step is 10^−34, above it 10^−33;
/// the u² term is far below either), so |u| < 10^−35 is the widest decade that
/// holds for both signs. Measured (D48SwiftWorkOrder.md Phase 0): 10^−35 fixes
/// all 109 tiny-argument misses in the boundary-stress sweep; 10^−34 breaks
/// exp(−9.99…E−35) in the nearest modes, 10^−33 breaks 43 probe lines.
pub const TINY_SCI_EXP: i64 = -35;

/// e^u for a tiny u (see TINY_SCI_EXP): 1 + u, decided by u's sign alone.
/// Rounds 1⁺ (just above one) or 1⁻ (just below) into decimal128.
pub fn onePlusTiny(positive: bool, rounding: Round, ctxnull: ?*Context) D128 {
    if (positive) {
        return finalize.finalize_128_ctxnull(false, -33, U128{ .v = n320.pow10_320(33) }, residue.RESIDUE_LT_HALF, rounding, ctxnull);
    }
    return finalize.finalize_128_ctxnull(false, -34, U128{ .v = n320.pow10_320(34) - 1 }, residue.RESIDUE_GT_HALF, rounding, ctxnull);
}

// MARK: - Tests

const expect = std.testing.expect;

test "ambiguous: tails near 0, half and a unit" {
    const p47 = n320.pow10_320(47);
    // 48 digits at qExp −47: drops 14 digits, unit 10^14.
    try expect(!ambiguous(p47 + 123_456_789_012, -47, 100)); // tail far from all three
    try expect(ambiguous(p47 + 50, -47, 100)); // near 0
    try expect(ambiguous(p47 + 50_000_000_000_000 - 3, -47, 100)); // near half
    try expect(ambiguous(p47 + 99_999_999_999_990, -47, 100)); // near the next unit
    try expect(!ambiguous(p47 + 50, -47, 0)); // exact values are never ambiguous
}
