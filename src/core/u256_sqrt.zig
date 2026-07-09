//! Exact integer floor square root over U256, shared by the D128 and D38 sqrt.
//! Scales the coefficient into a 75-76 digit integer R whose exact floor root is
//! 38 digits, then rounds from the exact remainder. Integer Newton from an
//! integer (bitLen-based) seed — no f64 sqrt (D-Z8/D-R12), keeping the core
//! float-free; the bidirectional ±1 pin makes the floor exact regardless of seed.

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

/// R / x where x = floor(sqrt(R)) always fits U128, so this takes the 256/128 path.
inline fn divU(r: U256, x: U256) U256 {
    verify(arith.isZero_bool_128(x.dw2(), x.dw3()), "");
    const qr = u256DivRem128(r, U128{ .v = x.lo() });
    return U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
}

/// The unique s with s^2 <= R < (s+1)^2.
fn isqrtFloor(r: U256) U256 {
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

// MARK: - Tests

const expectEqual = std.testing.expectEqual;

test "isqrtFloor is exact over a range" {
    // R is always > 0 in production (a nonzero coefficient scaled up).
    const cases = [_]u256{ 1, 2, 3, 4, 15, 16, 17, 1000000, (@as(u256, 1) << 200) + 12345 };
    for (cases) |rv| {
        const s = isqrtFloor(U256{ .v = rv }).v;
        try std.testing.expect(s * s <= rv);
        try std.testing.expect((s + 1) * (s + 1) > rv);
    }
}

test "sqrtFloorScaled: sqrt(2) rounds correctly" {
    // coeff 2, qExp 0, digitLen 1 → sqrt(2) = 1.41421356...e...; check s^2 <= R.
    const f = sqrtFloorScaled(U128{ .v = 2 }, 0, 1);
    // s is the 38-digit floor root of 2·10^scaleUp; residue is non-exact.
    try std.testing.expect(f.residue != residue.RESIDUE_EXACT);
    // Reconstruct: (s at resultQExp)^2 should be ~2. Just sanity-check digit count.
    try std.testing.expectEqual(@as(i64, 38), calc.digitLen_int_256(f.s.dw0(), f.s.dw1(), f.s.dw2(), f.s.dw3()));
}

test "sqrtFloorScaled: perfect square is exact" {
    // coeff 4, digitLen 1 → sqrt(4)=2 exactly (as a scaled integer root).
    const f = sqrtFloorScaled(U128{ .v = 4 }, 0, 1);
    try std.testing.expectEqual(residue.RESIDUE_EXACT, f.residue);
}
