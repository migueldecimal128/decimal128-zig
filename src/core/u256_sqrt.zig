// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Exact integer floor square root over U256, for the D128 squareRoot. It scales the coefficient into a 75-76 digit integer R whose
//! exact floor root is 38 digits, then rounds from the exact remainder.
//!
//! In Zig: integer Newton from an integer (bitLen-based) seed -- no f64 sqrt
//! (D-Z8/D-R12), keeping the core float-free; the bidirectional +-1 pin makes the floor
//! exact regardless of seed.

const std = @import("std");
const U128 = @import("../primitive/u128.zig").U128;
const U256 = @import("../primitive/u256.zig").U256;
const u256mod = @import("../primitive/u256.zig");
const addsub = @import("../primitive/u256_addsub.zig");
const u256mul = @import("../primitive/u256_mul.zig");
const u256DivRem128 = @import("../primitive/u256_div.zig").u256DivRem128;
const mulPow10_256_128 = @import("../primitive/mul_pow10.zig").mulPow10_256_128;
const arith = @import("../primitive/u128_arith.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const verify = @import("../verify.zig").verify;

pub const SqrtFloor = struct {
    resultQExp: i64,
    s: U256,
    residue: Residue,
};

// MARK: - U256 spellings (keep the iteration readable)

pub fn sqrtFloorScaled(coeff: U128, qExp: i64, digitLen: i64) SqrtFloor {
    var scaleUp = 76 - digitLen;
    if (((scaleUp - qExp) & 1) != 0) {
        scaleUp -= 1; // keep (scaleUp - qExp) even
    }
    const r = mulPow10_256_128(coeff.dw0(), coeff.dw1(), scaleUp);

    const s = isqrtFloor(r); // exact: s^2 <= R < (s+1)^2
    const rem = subU(r, sqrU(s)); // exact remainder, 0 <= rem <= 2s

    // rem==0 → exact; rem<=s → below half; else above. A HALF tie is impossible.
    const res: Residue = if (rem.v == 0)
        residue.RESIDUE_EXACT
    else if (rem.v <= s.v)
        residue.RESIDUE_LT_HALF
    else
        residue.RESIDUE_GT_HALF;

    const resultQExp = (qExp - scaleUp) >> 1; // (qExp - scaleUp) even → exact
    return SqrtFloor{ .resultQExp = resultQExp, .s = s, .residue = res };
}

/// Exact integer floor square root: returns the unique `s` with
/// `s^2 <= R < (s+1)^2`. Integer Newton -- one unconditional step from the seed
/// makes the iterate an overestimate (the integer-Newton invariant
/// `x >= floor(sqrtR)`), then it descends until it stops decreasing. A
/// bidirectional +/-1 pin makes the exact-floor guarantee independent of any
/// seed/rounding edge case.
pub fn isqrtFloor(r: U256) U256 {
    const b = calc.bitLen_int_256(r.dw0(), r.dw1(), r.dw2(), r.dw3());
    // ~2^(b/2), within sqrt(2) of sqrt(R) and < 2^127 (fits U128).
    const seed = U256.from_lo(@as(u128, 1) << @intCast(@divTrunc(b, 2)));
    var x = if (seed.v < U256.one().v) U256.one() else seed;
    x = shr1U(addU(x, divU(r, x))); // now x >= floor(sqrt(R))
    while (true) {
        const y = shr1U(addU(x, divU(r, x)));
        if (y.v >= x.v) {
            break;
        }
        x = y;
    }
    while (sqrU(x).v > r.v) {
        x = subU(x, U256.one());
    }
    while (sqrU(addU(x, U256.one())).v <= r.v) {
        x = addU(x, U256.one());
    }
    return x;
}

inline fn sqrU(x: U256) U256 {
    return u256mul.mul_256_256x256(x.dw0(), x.dw1(), x.dw2(), x.dw3(), x.dw0(), x.dw1(), x.dw2(), x.dw3());
}
inline fn addU(x: U256, y: U256) U256 {
    return addsub.add_256_256x256(x.dw0(), x.dw1(), x.dw2(), x.dw3(), y.dw0(), y.dw1(), y.dw2(), y.dw3());
}
inline fn subU(x: U256, y: U256) U256 {
    return addsub.sub_256_256x256(x.dw0(), x.dw1(), x.dw2(), x.dw3(), y.dw0(), y.dw1(), y.dw2(), y.dw3());
}
inline fn shr1U(x: U256) U256 {
    return u256mod.shr1_256_256(x.dw0(), x.dw1(), x.dw2(), x.dw3());
}

/// `R / x` where `x = floor(sqrtR)` is <=38 digits < 2^127 -- it always fits U128, so
/// this takes the 256/128 path instead of general 256/256 Knuth. The seed
/// widens a U128 (hi==0) and every iterate stays ~= sqrtR, so the invariant holds.
inline fn divU(R: U256, x: U256) U256 {
    verify(arith.isZero_bool_128(x.dw2(), x.dw3()), "");
    const qr = u256DivRem128(R, U128{ .v = x.lo() });
    return U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
}
