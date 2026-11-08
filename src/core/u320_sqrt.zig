//! Exact integer floor square root for the D48 sqrt (D-4: separate from the
//! shared U256 `sqrtFloorScaled`, which d128_sqrt keeps using unchanged).
//! Scales the coefficient into a 95-96 digit integer R whose exact floor root is
//! 48 digits, then classifies the exact remainder. The root is the Newton
//! isqrt_320 kernel (Phase 6; Phase 1 used std.math.sqrt).

const std = @import("std");
const n320 = @import("../primitive/u320_native.zig");
const isqrt = @import("../primitive/u320_isqrt.zig");
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const verify = @import("../verify.zig").verify;

pub const SqrtFloor48 = struct {
    resultQExp: i64,
    s: u320,
    residue: Residue,
};

pub fn sqrtFloorScaled48(coeff: u160, qExp: i64, digitLen: i64) SqrtFloor48 {
    verify(coeff != 0, "");
    var scaleUp = 96 - digitLen;
    if (((scaleUp - qExp) & 1) != 0) {
        scaleUp -= 1; // keep (scaleUp - qExp) even
    }
    const r = n320.mulPow10_320(coeff, scaleUp);

    const s: u320 = isqrt.isqrt_320(r); // exact: s^2 <= R < (s+1)^2
    const rem = r - s * s; // exact remainder, 0 <= rem <= 2s

    // rem==0 → exact; rem<=s → below half; else above. A HALF tie is impossible.
    const res: Residue = if (rem == 0)
        residue.RESIDUE_EXACT
    else if (rem <= s)
        residue.RESIDUE_LT_HALF
    else
        residue.RESIDUE_GT_HALF;

    const resultQExp = (qExp - scaleUp) >> 1; // (qExp - scaleUp) even → exact
    return .{ .resultQExp = resultQExp, .s = s, .residue = res };
}

const expectEqual = std.testing.expectEqual;

test "sqrtFloorScaled48: 48-digit roots" {
    // sqrt(4) → 2·10^47 exactly.
    const f = sqrtFloorScaled48(4, 0, 1);
    try expectEqual(residue.RESIDUE_EXACT, f.residue);
    try expectEqual(@as(i64, 48), n320.digitLen_320(f.s));
    // sqrt(2): 48-digit floor root, inexact.
    const g = sqrtFloorScaled48(2, 0, 1);
    try expectEqual(@as(i64, 48), n320.digitLen_320(g.s));
    try std.testing.expect(g.residue != residue.RESIDUE_EXACT);
}
