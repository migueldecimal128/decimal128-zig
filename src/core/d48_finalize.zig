//! Round a (sign, qExp, coefficient, residue) into a 48-digit D48 (round-half-
//! even). The D48 equivalent of d38_finalize_128/256: one entry over u320.

const std = @import("std");
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const n320 = @import("../primitive/u320_native.zig");
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const verify = @import("../verify.zig").verify;

inline fn roundsHalfEven(res: Residue, coeff: u320) bool {
    return (res == residue.RESIDUE_GT_HALF) or ((res == residue.RESIDUE_HALF) and ((coeff & 1) != 0));
}

/// Round a < 10^48 coefficient by `res`; a carry to 10^48 rescales to 10^47, qExp+1.
fn d48_scaleDownTail(sign: bool, qExp: i64, coeff: u320, res: Residue) D48 {
    verify(coeff < n320.pow10_320(48), "");
    const candidate = coeff + @intFromBool(roundsHalfEven(res, coeff));
    if (candidate < n320.pow10_320(48)) {
        if (candidate == 0) {
            return d48mod.D48_ZERO;
        }
        return d48mod.d48_fromSignQExp_160(sign, qExp, @intCast(candidate));
    }
    // Round pushed us to == 10^48: scale down by 10 (exact).
    verify(candidate == n320.pow10_320(48), "");
    return d48mod.d48_fromSignQExp_160(sign, qExp + 1, @intCast(n320.pow10_320(47)));
}

pub fn d48_finalize_320(sign: bool, qExp: i64, coeff: u320, res: Residue) D48 {
    const digitLen = n320.digitLen_320(coeff);
    if (digitLen <= 48) {
        return d48_scaleDownTail(sign, qExp, coeff, res);
    }
    const qDelta = digitLen - 48;
    const qr = n320.divPow10_q320res(coeff, qDelta);
    const totalResidue = residue.residueMerge(qr.residue, res);
    return d48_scaleDownTail(sign, qExp + qDelta, qr.quot, totalResidue);
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "d48_finalize keeps <= 48-digit exact values" {
    const c: u320 = n320.pow10_320(48) - 1; // 48 nines
    const d = d48_finalize_320(false, 3, c, residue.RESIDUE_EXACT);
    try expectEqual(@as(u160, @intCast(c)), d48mod.d48_u160(d));
    try expectEqual(@as(i64, 3), d48mod.d48_qExp(d));
}

test "d48_finalize rounds 49 nines up to 10^48 and rescales" {
    const c: u320 = n320.pow10_320(49) - 1; // 49 nines → 10^48 after rounding → 10^47, qExp+2
    const d = d48_finalize_320(false, 0, c, residue.RESIDUE_EXACT);
    try expectEqual(@as(u160, @intCast(n320.pow10_320(47))), d48mod.d48_u160(d));
    try expectEqual(@as(i64, 2), d48mod.d48_qExp(d));
}

test "d48_finalize half-even tie on a 96-digit value" {
    // 10^95 + 5·10^47 (96 digits): drop 48 → quotient 10^47 (even), remainder exactly half → keep.
    const c: u320 = n320.pow10_320(95) + 5 * n320.pow10_320(47);
    const d = d48_finalize_320(false, 0, c, residue.RESIDUE_EXACT);
    try expectEqual(@as(u160, @intCast(n320.pow10_320(47))), d48mod.d48_u160(d));
    try expectEqual(@as(i64, 48), d48mod.d48_qExp(d));
    // The same tie with an incoming sticky residue rounds up.
    const d2 = d48_finalize_320(false, 0, c, residue.RESIDUE_LT_HALF);
    try expectEqual(@as(u160, @intCast(n320.pow10_320(47) + 1)), d48mod.d48_u160(d2));
}
