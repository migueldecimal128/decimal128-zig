//! D38 square root (round-half-even) via the exact scaled integer floor root.

const std = @import("std");
const d38mod = @import("d38.zig");
const D38 = d38mod.D38;
const d38fin = @import("d38_finalize.zig");
const u256_sqrt = @import("u256_sqrt.zig");
const verify = @import("../verify.zig").verify;

pub fn d38_sqrt(x: D38) D38 {
    if (d38mod.d38_isZero(x)) {
        // sqrt(±0) = +0 with halved exponent; the internal domain has no −0.
        return d38mod.d38_fromSignQExp_64x64(false, d38mod.d38_qExp(x) >> 1, 0, 0);
    }
    verify(!d38mod.d38_signFlag(x), "");

    const f = u256_sqrt.sqrtFloorScaled(d38mod.d38_u128(x), d38mod.d38_qExp(x), d38mod.d38_digitLen(x));
    return d38fin.d38_finalize_256(false, f.resultQExp, f.s, f.residue);
}

const expect = std.testing.expect;

test "d38 sqrt of perfect squares and non-squares" {
    // sqrt(4) = 2.
    const r = d38_sqrt(d38mod.d38_fromSignQExp_64x64(false, 0, 4, 0));
    try expect(d38mod.d38_sciExp(r) == 0); // magnitude ~2
    // sqrt(0) = 0.
    try expect(d38mod.d38_isZero(d38_sqrt(d38mod.D38_ZERO)));
    // sqrt(2) is irrational → 38-digit result, sciExp 0.
    const s2 = d38_sqrt(d38mod.d38_fromSignQExp_64x64(false, 0, 2, 0));
    try expect(d38mod.d38_sciExp(s2) == 0);
    try expect(d38mod.d38_digitLen(s2) == 38);
}
