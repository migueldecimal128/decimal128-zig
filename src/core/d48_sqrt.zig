//! D48 square root (round-half-even) via the exact scaled integer floor root.

const std = @import("std");
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const d48fin = @import("d48_finalize.zig");
const u320_sqrt = @import("u320_sqrt.zig");
const verify = @import("../verify.zig").verify;
const U192 = @import("../primitive/u320.zig").U192;

pub fn d48_sqrt(x: D48) D48 {
    if (d48mod.d48_isZero(x)) {
        // sqrt(±0) = +0 with halved exponent; the internal domain has no −0.
        return d48mod.d48_fromSignQExp_160(false, d48mod.d48_qExp(x) >> 1, U192.zero());
    }
    verify(!d48mod.d48_signFlag(x), "");

    const f = u320_sqrt.sqrtFloorScaled48(d48mod.d48_u160(x), d48mod.d48_qExp(x), d48mod.d48_digitLen(x));
    return d48fin.d48_finalize_320(false, f.resultQExp, f.s, f.residue);
}

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

fn mk(sign: bool, qExp: i64, c: u192) D48 {
    return d48mod.d48_fromSignQExp_160(sign, qExp, .{ .v = c });
}

test "d48 sqrt" {
    try expectEqual(@as(i64, 0), d48mod.d48_sciExp(d48_sqrt(mk(false, 0, 4))));
    try expect(d48mod.d48_isZero(d48_sqrt(d48mod.D48_ZERO)));
    const s2 = d48_sqrt(mk(false, 0, 2));
    try expect(d48mod.d48_digitLen(s2) == 48);
    // 1.41421356237309504880168872420969807856967187538 (48 digits, rounded).
    try expectEqual(@as(u192, 141421356237309504880168872420969807856967187538), d48mod.d48_u160(s2).v);
}
