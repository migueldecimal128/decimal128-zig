//! D38 divide (round-half-even). A 38-digit-precision quotient lands in
//! [10^37, 10^39) — 38 or 39 digits, so it can exceed U128; the full U256
//! quotient is handed to d38_finalize_256 which scales the 39-digit case down.

const std = @import("std");
const d38mod = @import("d38.zig");
const D38 = d38mod.D38;
const d38fin = @import("d38_finalize.zig");
const U256 = @import("../primitive/u256.zig").U256;
const mulPow10_256_128 = @import("../primitive/mul_pow10.zig").mulPow10_256_128;
const residue = @import("../primitive/residue.zig");
const u256DivRem128 = @import("../primitive/u256_div.zig").u256DivRem128;
const verify = @import("../verify.zig").verify;

pub fn d38_divide(x: D38, y: D38) D38 {
    verify(!d38mod.d38_isZero(y), "");
    if (d38mod.d38_isZero(x)) {
        return d38mod.D38_ZERO;
    }
    const zSign = d38mod.d38_signFlag(x) != d38mod.d38_signFlag(y);
    const digitLenDelta = d38mod.d38_digitLen(x) - d38mod.d38_digitLen(y);
    const numeratorScale = 38 - digitLenDelta;
    verify(numeratorScale > 0, "");

    const scaledNumerator = mulPow10_256_128(x.coeffLo64, x.coeffHi64, numeratorScale);
    const yU128 = d38mod.d38_u128(y);
    const qr = u256DivRem128(scaledNumerator, yU128);
    const quot = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
    const res = residue.residueFromRemainderDivisor_128(qr.remDw0, qr.remDw1, yU128.dw0(), yU128.dw1());

    const qExp = d38mod.d38_qExp(x) - d38mod.d38_qExp(y) - numeratorScale;
    return d38fin.d38_finalize_256(zSign, qExp, quot, res);
}

const expect = std.testing.expect;

test "d38 divide" {
    // 6 / 3 = 2.
    const r = d38_divide(d38mod.d38_fromSignQExp_64x64(false, 0, 6, 0), d38mod.d38_fromSignQExp_64x64(false, 0, 3, 0));
    try expect(d38mod.d38_sciExp(r) == 0);
    try expect(d38mod.d38_u128(r).v == std.math.pow(u128, 10, 37) * 2 or d38mod.d38_u128(r).v == 2);
    // 1 / 4 = 0.25, exact → sciExp -1.
    const q = d38_divide(d38mod.d38_fromSignQExp_64x64(false, 0, 1, 0), d38mod.d38_fromSignQExp_64x64(false, 0, 4, 0));
    try expect(d38mod.d38_sciExp(q) == -1);
    // -8 / 2 = -4.
    const n = d38_divide(d38mod.d38_fromSignQExp_64x64(true, 0, 8, 0), d38mod.d38_fromSignQExp_64x64(false, 0, 2, 0));
    try expect(d38mod.d38_signFlag(n) and d38mod.d38_sciExp(n) == 0);
}
