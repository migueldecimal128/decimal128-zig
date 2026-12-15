//! Exact integer floor square root of a 48-digit coefficient, the U320 counterpart of
//! U256Sqrt's sqrtFloorScaled (which d128_sqrt uses). Scales the coefficient into a
//! 95-96 digit integer R whose exact floor root is 48 digits, then classifies the exact
//! remainder. The root is the Newton isqrt_320 kernel (U320Isqrt). Nothing in the
//! library uses it now (the D48 sqrt did; that domain is gone); u320_test.zig tests
//! the kernels under it.

const std = @import("std");
const u320m = @import("../primitive/u320.zig");
const U192 = u320m.U192;
const U320 = u320m.U320;
const mulm = @import("../primitive/u320_mul.zig");
const pow10m = @import("../primitive/u320_pow10.zig");
const isqrtm = @import("../primitive/u320_isqrt.zig");
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const verify = @import("../verify.zig").verify;

pub const SqrtFloor48 = struct {
    resultQExp: i64,
    s: U320,
    residue: Residue,
};

/// Scales the coefficient into a 95-96 digit integer R whose exact floor root
/// has 48 digits, then classifies the exact remainder. The root is the Newton
/// isqrt_320 kernel.
pub fn sqrtFloorScaled48(coeff: U192, qExp: i64, digitLen: i64) SqrtFloor48 {
    verify(!coeff.isZero(), "");
    var scaleUp = 96 - digitLen;
    if (((scaleUp - qExp) & 1) != 0) {
        scaleUp -= 1; // keep (scaleUp − qExp) even
    }
    const r = mulm.mulPow10_320(U320.fromU192(coeff), scaleUp);

    const s = U320.fromU192(isqrtm.isqrt_320(r)); // exact: s² ≤ R < (s+1)²
    const rem = u320m.sub_320_320x320(r, mulm.mul_320_192x192(s.toU192(), s.toU192())); // 0 ≤ rem ≤ 2s

    // rem == 0 → exact; rem ≤ s → below half; else above half. A HALF tie is
    // impossible: (s+½)² = s²+s+¼ and rem is an integer.
    const res: Residue = if (rem.isZero())
        residue.RESIDUE_EXACT
    else if (u320m.cmp_int_320x320(rem, s) <= 0)
        residue.RESIDUE_LT_HALF
    else
        residue.RESIDUE_GT_HALF;

    const resultQExp = (qExp - scaleUp) >> 1; // (qExp − scaleUp) is even ⇒ exact
    return .{ .resultQExp = resultQExp, .s = s, .residue = res };
}
