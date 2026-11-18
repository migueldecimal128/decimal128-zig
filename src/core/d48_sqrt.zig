//! D48 square root (round-half-even) via the exact scaled integer floor root.

const std = @import("std");
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const d48fin = @import("d48_finalize.zig");
const u320_sqrt = @import("u320_sqrt.zig");
const verify = @import("../verify.zig").verify;
const U192 = @import("../primitive/u320.zig").U192;

/// D48 square root (ties-to-even) via the exact scaled integer floor root.
pub fn d48_sqrt(x: D48) D48 {
    if (d48mod.d48_isZero(x)) {
        // sqrt(±0) = +0 with halved exponent; the internal domain has no −0.
        return d48mod.d48_fromSignQExp_160(false, d48mod.d48_qExp(x) >> 1, U192.zero());
    }
    verify(!d48mod.d48_signFlag(x), "");

    const f = u320_sqrt.sqrtFloorScaled48(d48mod.d48_u160(x), d48mod.d48_qExp(x), d48mod.d48_digitLen(x));
    return d48fin.d48_finalize_320(false, f.resultQExp, f.s, f.residue);
}
