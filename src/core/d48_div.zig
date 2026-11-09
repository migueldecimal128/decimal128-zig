//! D48 divide (round-half-even). Mirrors d38_divide: the numerator is scaled so
//! the quotient lands in [10^47, 10^49) — 48 or 49 digits — and the full u320
//! quotient goes to d48_finalize_320, which scales the 49-digit case down. So
//! the result always has exactly 48 digits, exact quotients included. The
//! division is the 320÷160 MG kernel (Swift D48Div.swift).

const std = @import("std");
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const d48fin = @import("d48_finalize.zig");
const U320 = @import("../primitive/u320.zig").U320;
const mulm = @import("../primitive/u320_mul.zig");
const pow10m = @import("../primitive/u320_pow10.zig");
const divmg = @import("../primitive/u320_div_mg.zig");
const verify = @import("../verify.zig").verify;

pub fn d48_divide(x: D48, y: D48) D48 {
    verify(!d48mod.d48_isZero(y), "");
    if (d48mod.d48_isZero(x)) {
        return d48mod.D48_ZERO;
    }
    const zSign = d48mod.d48_signFlag(x) != d48mod.d48_signFlag(y);
    const digitLenDelta = d48mod.d48_digitLen(x) - d48mod.d48_digitLen(y);
    const numeratorScale = 48 - digitLenDelta;
    verify(numeratorScale > 0, "");

    // At most 48 + digitLen(y) <= 96 digits: fits u320.
    const scaledNumerator = mulm.mulPow10_320(d48mod.d48_u320(x), numeratorScale);
    const qr = divmg.divRem_320_160_mg(scaledNumerator, d48mod.d48_u160(y));
    const res = pow10m.residueFromRemainderDivisor_320(U320.fromU192(qr.rem()), d48mod.d48_u320(y));

    // x/y = quotient × 10^(qExp(x) − qExp(y) − numeratorScale).
    const qExp = d48mod.d48_qExp(x) - d48mod.d48_qExp(y) - numeratorScale;
    return d48fin.d48_finalize_320(zSign, qExp, qr.quot(), res);
}

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

fn f(sign: bool, qExp: i64, c: u192) D48 {
    return d48mod.d48_fromSignQExp_160(sign, qExp, .{ .v = c });
}
fn coeffOf(x: D48) u192 {
    return d48mod.d48_u160(x).v;
}

test "d48 divide pads exact quotients to 48 digits" {
    // 6 / 3 = 2 → 2·10^47 at qExp -47.
    const r = d48_divide(f(false, 0, 6), f(false, 0, 3));
    try expectEqual(@as(u192, 2) * std.math.pow(u192, 10, 47), coeffOf(r));
    try expectEqual(@as(i64, -47), d48mod.d48_qExp(r));
    // 1 / 3 = 0.(48 threes).
    const t = d48_divide(f(false, 0, 1), f(false, 0, 3));
    try expectEqual((std.math.pow(u192, 10, 48) - 1) / 3, coeffOf(t));
    try expectEqual(@as(i64, -48), d48mod.d48_qExp(t));
    // 2 / 3 = 0.(47 sixes)7 (rounds up).
    const s = d48_divide(f(false, 0, 2), f(true, 0, 3));
    try expect(d48mod.d48_signFlag(s));
    try expectEqual((std.math.pow(u192, 10, 48) - 1) / 3 * 2 + 1, coeffOf(s));
}
