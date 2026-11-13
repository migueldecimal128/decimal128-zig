//! D48 decision helpers (D48ZigWorkOrder.md Z-4; Swift D48Decide.swift): the
//! rounding-boundary test that gates the exact rules, the exact-result emitter,
//! the tiny-argument rule, the Inexact signal, and the one rounding of a D48
//! result into decimal128. There is no slow path: an ambiguous D48 result that
//! no exact rule decides is rounded as is -- the documented 1-ulp gap
//! (CrossPlatformArchitecture.md §12, "Transcendental accuracy").

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const finalize = @import("finalize.zig");
const U128 = @import("../primitive/u128.zig").U128;
const U256 = @import("../primitive/u256.zig").U256;
const u320m = @import("../primitive/u320.zig");
const U320 = u320m.U320;
const mulm = @import("../primitive/u320_mul.zig");
const pow10m = @import("../primitive/u320_pow10.zig");
const recip = @import("../primitive/div_pow10_recipmul320.zig");
const tables = @import("../primitive/primitive_tables.zig");
const digitLen_int_128 = @import("../primitive/calc_bit_len_digit_len.zig").digitLen_int_128;
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const verify = @import("../verify.zig").verify;

/// True if a value R = coeff·10^qExp, known only to within ±e units of its last
/// digit, could round differently into decimal128 than R itself: the digits that
/// rounding drops (to 34 digits, or further in the subnormal range) lie within e
/// of 0, of half a unit, or of a whole unit. e == 0 means R is exact.
///
/// The unit 10^drop is never built as a value (Z-3): each comparison against it
/// is cmp_int_320_pow10. tail ≥ unit − e ⇔ tail + e ≥ 10^drop, and (the unit is
/// even) |tail − unit/2| ≤ e ⇔ 2·tail − 2e ≤ 10^drop ≤ 2·tail + 2e.
pub fn d48_ambiguous(coeff: U320, qExp: i64, e: U320) bool {
    if (coeff.isZero() or e.isZero()) {
        return false;
    }
    const len = pow10m.digitLen_320(coeff);
    var drop = len - 34;
    if (qExp + drop < -6176) {
        drop = -6176 - qExp;
    }
    if (drop <= 0) {
        return true; // R is representable, the true value is not
    }
    if (drop > 96) {
        return u320m.cmp_int_320x320(coeff, e) <= 0; // far below half a unit unless ~0
    }
    const q = recip.divPow10_q320res_320_recipmul(coeff, drop).quot();
    const tail = u320m.sub_320_320x320(coeff, mulm.mulPow10_320(q, drop));
    if (u320m.cmp_int_320x320(tail, e) <= 0) {
        return true;
    }
    if (pow10m.cmp_int_320_pow10(u320m.add_320_320x320(tail, e), drop) >= 0) {
        return true;
    }
    const twoTail = u320m.add_320_320x320(tail, tail);
    const twoE = u320m.add_320_320x320(e, e);
    if (pow10m.cmp_int_320_pow10(u320m.add_320_320x320(twoTail, twoE), drop) < 0) {
        return false;
    }
    if (u320m.cmp_int_320x320(twoTail, twoE) <= 0) {
        return true;
    }
    return pow10m.cmp_int_320_pow10(u320m.sub_320_320x320(twoTail, twoE), drop) <= 0;
}

/// Emit an exact result c·10^q (c with trailing zeros stripped) at the exponent
/// closest to `preferred`: pad zeros toward it, at most to 34 digits and not
/// below Etiny (IEEE 754-2019 §5.2 / the D128 ops' preferred-exponent rule).
pub fn d48_exactWithPreferred(sign: bool, cIn: U128, qIn: i64, preferred: i64, rounding: Round, ctxnull: ?*Context) D128 {
    var c = cIn;
    var q = qIn;
    if (preferred < q) {
        const len = digitLen_int_128(c.dw0(), c.dw1());
        var pad = @min(q - preferred, 34 - len);
        if (q > -6176) {
            pad = @min(pad, q + 6176);
        } else {
            pad = 0;
        }
        if (pad > 0) {
            c = mulPow10_128_128(c.dw0(), c.dw1(), pad);
            q -= pad;
        }
    }
    return finalize.finalize_128_ctxnull(sign, q, c, residue.RESIDUE_EXACT, rounding, ctxnull);
}

/// Signal Inexact on a result whose D48 value happened to land on a decimal128
/// point although the true value is not exact (its tail fell below 48 digits).
pub fn d48_forceInexact(dd: D128, ctxnull: ?*Context) D128 {
    if (ctxnull) |c| {
        return ctx_mod.ctxSignalInexact_ctxnull(c, dd);
    }
    return dd;
}

/// The tiny-argument rule: e^u for sciExp(u) < TINY_SCI_EXP is decided by u's
/// sign (d48_onePlusTiny). exp10 and pow test their base-10 argument against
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
pub fn d48_onePlusTiny(positive: bool, rounding: Round, ctxnull: ?*Context) D128 {
    return d48_nudge_320(false, 0, U320.fromDw0(1), positive, rounding, ctxnull);
}

/// round(v ± tiny) for an exact value v = ±coeff·10^qExp (coeff != 0, below
/// 10^77): v moved toward +∞ (`up`) or −∞ by less than any ulp, rounded once
/// into decimal128, Inexact (LogP1ExpM1WorkOrder.md §3, the nudge helper;
/// d48_onePlusTiny is v = 1). v may be a decimal128 point, a midpoint, or any
/// other value. coeff is first scaled to at least 35 digits, so the final round
/// always drops a digit; the tiny is then a residue below coeff's last digit:
/// magnitude up is coeff + (0, ½), magnitude down (coeff − 1) + (½, 1).
pub fn d48_nudge_320(sign: bool, qExp: i64, coeffIn: U320, up: bool, rounding: Round, ctxnull: ?*Context) D128 {
    var c = coeffIn;
    var q = qExp;
    const len = pow10m.digitLen_320(c);
    if (len < 35) {
        c = mulm.mulPow10_320(c, 35 - len);
        q -= 35 - len;
    }
    const magnitudeUp = (up != sign);
    if (!magnitudeUp) {
        c = u320m.sub_320_320x320(c, U320.fromDw0(1));
    }
    verify(c.dw4() == 0, "");
    const r = if (magnitudeUp) residue.RESIDUE_LT_HALF else residue.RESIDUE_GT_HALF;
    return finalize.finalize_256_ctxnull(sign, q, U256.new(c.dw0(), c.dw1(), c.dw2(), c.dw3()), r, rounding, ctxnull);
}

/// d48_ambiguous on a D48 result with e in units of its 48th significant digit:
/// the coefficient is padded to 48 digits first, so the test does not depend on
/// how many trailing zeros the D48 operation left.
pub fn d48_ambiguous48(r: D48, e: U320) bool {
    if (d48mod.d48_isZero(r)) {
        return false;
    }
    var c = d48mod.d48_u320(r);
    var q = d48mod.d48_qExp(r);
    const len = pow10m.digitLen_320(c);
    if (len < d48mod.D48_DIGITS) {
        c = mulm.mulPow10_320(c, d48mod.D48_DIGITS - len);
        q -= d48mod.D48_DIGITS - len;
    }
    return d48_ambiguous(c, q, e);
}

/// Round a D48 result once into decimal128.
pub fn finalizeD48_ctxnull(r: D48, rounding: Round, ctxnull: ?*Context) D128 {
    const c = d48mod.d48_u320(r);
    return finalize.finalize_256_ctxnull(d48mod.d48_signFlag(r), d48mod.d48_qExp(r), U256.new(c.dw0(), c.dw1(), c.dw2(), 0), residue.RESIDUE_EXACT, rounding, ctxnull);
}

// MARK: - Tests

const expect = std.testing.expect;

fn amb(coeff: u320, qExp: i64, e: u320) bool {
    return d48_ambiguous(.{ .v = coeff }, qExp, .{ .v = e });
}

test "d48_ambiguous: tails near 0, half and a unit" {
    const p47: u320 = std.math.pow(u320, 10, 47);
    // 48 digits at qExp −47: drops 14 digits, unit 10^14.
    try expect(!amb(p47 + 123_456_789_012, -47, 100)); // tail far from all three
    try expect(amb(p47 + 50, -47, 100)); // near 0
    try expect(amb(p47 + 50_000_000_000_000 - 3, -47, 100)); // near half
    try expect(amb(p47 + 50_000_000_000_000 + 100, -47, 100)); // near half, from above
    try expect(!amb(p47 + 50_000_000_000_000 + 101, -47, 100)); // just outside
    try expect(amb(p47 + 99_999_999_999_990, -47, 100)); // near the next unit
    try expect(!amb(p47 + 50, -47, 0)); // exact values are never ambiguous
}
