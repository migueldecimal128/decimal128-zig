//! Round a (sign, qExp, coefficient, residue) into a 48-digit D48 (round-half-
//! even): one entry over U320 (Swift D48Finalize.swift), where D38 has
//! d38_finalize_128 and d38_finalize_256.

const std = @import("std");
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const verify = @import("../verify.zig").verify;
const u320m = @import("../primitive/u320.zig");
const U320 = u320m.U320;
const pow10m = @import("../primitive/u320_pow10.zig");
const recip = @import("../primitive/div_pow10_recipmul320.zig");
const Quot320Residue = @import("../primitive/quot320_residue.zig").Quot320Residue;

// 10^47 and 10^48 as literals (Z-3, Swift D-4): the carry check and the carry
// result; every other power of ten is read at its width.
const D48_POW10_47 = U320{ .v = 0x1184_27B3_B4A0_5BC8_A8A4_DE84_5986_8000_0000_0000 };
const D48_POW10_48 = U320{ .v = 0xAF29_8D05_0E43_95D6_9670_B12B_7F41_0000_0000_0000 };

inline fn roundsHalfEven(res: Residue, coeff: U320) bool {
    return (res == residue.RESIDUE_GT_HALF) or ((res == residue.RESIDUE_HALF) and ((coeff.dw0() & 1) != 0));
}

/// Round a < 10^48 coefficient by `res`; a carry to 10^48 rescales to 10^47 at
/// qExp + 1.
fn d48_scaleDownTail(sign: bool, qExp: i64, coeff: U320, res: Residue) D48 {
    verify(u320m.isLt_bool_320x320(coeff, D48_POW10_48), "");
    const candidate = if (roundsHalfEven(res, coeff)) u320m.add_320_320x64(coeff, 1) else coeff;
    if (u320m.isLt_bool_320x320(candidate, D48_POW10_48)) {
        if (candidate.isZero()) {
            return d48mod.D48_ZERO;
        }
        return d48mod.d48_fromSignQExp_160(sign, qExp, candidate.toU192());
    }
    // Round pushed us to == 10^48: scale down by 10 (exact).
    verify(candidate.v == D48_POW10_48.v, "");
    return d48mod.d48_fromSignQExp_160(sign, qExp + 1, D48_POW10_47.toU192());
}

pub fn d48_finalize_320(sign: bool, qExp: i64, coeff: U320, res: Residue) D48 {
    const digitLen = pow10m.digitLen_320(coeff);
    if (digitLen <= 48) {
        return d48_scaleDownTail(sign, qExp, coeff, res);
    }
    const qDelta = digitLen - 48;
    // Fast paths for the common drops (Z-6, Swift Phase 5): products of two
    // 48-digit values have 95-96 digits; divide quotients 49.
    var qr: Quot320Residue = undefined;
    if (qDelta == 48) {
        qr = recip.divPow10_q320res_320_recipmul_48(coeff);
    } else if (qDelta == 47) {
        qr = recip.divPow10_q320res_320_recipmul_47(coeff);
    } else if (qDelta == 1) {
        qr = recip.divPow10_q320res_320_recipmul_1(coeff);
    } else {
        qr = recip.divPow10_q320res(coeff, qDelta);
    }
    const totalResidue = residue.residueMerge(qr.residue, res);
    return d48_scaleDownTail(sign, qExp + qDelta, qr.quot(), totalResidue);
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

fn p10(k: u32) u320 {
    return std.math.pow(u320, 10, k);
}
fn coeffOf(x: D48) u320 {
    return d48mod.d48_u320(x).v;
}

test "d48 finalize literals" {
    try expectEqual(p10(47), D48_POW10_47.v);
    try expectEqual(p10(48), D48_POW10_48.v);
}

test "d48_finalize keeps <= 48-digit exact values" {
    const c: u320 = p10(48) - 1; // 48 nines
    const d = d48_finalize_320(false, 3, .{ .v = c }, residue.RESIDUE_EXACT);
    try expectEqual(c, coeffOf(d));
    try expectEqual(@as(i64, 3), d48mod.d48_qExp(d));
}

test "d48_finalize rounds 49 nines up to 10^48 and rescales" {
    const c: u320 = p10(49) - 1; // 49 nines → 10^48 after rounding → 10^47, qExp+2
    const d = d48_finalize_320(false, 0, .{ .v = c }, residue.RESIDUE_EXACT);
    try expectEqual(p10(47), coeffOf(d));
    try expectEqual(@as(i64, 2), d48mod.d48_qExp(d));
}

test "d48_finalize half-even tie on a 96-digit value" {
    // 10^95 + 5·10^47 (96 digits): drop 48 → quotient 10^47 (even), remainder exactly half → keep.
    const c: u320 = p10(95) + 5 * p10(47);
    const d = d48_finalize_320(false, 0, .{ .v = c }, residue.RESIDUE_EXACT);
    try expectEqual(p10(47), coeffOf(d));
    try expectEqual(@as(i64, 48), d48mod.d48_qExp(d));
    // The same tie with an incoming sticky residue rounds up.
    const d2 = d48_finalize_320(false, 0, .{ .v = c }, residue.RESIDUE_LT_HALF);
    try expectEqual(p10(47) + 1, coeffOf(d2));
}
