//! D38 — the 38-digit internal extended-precision domain (round-half-even, no
//! flags, no rounding modes) used by the exp/ln/log10 Padé kernels. Coefficient
//! as dword limbs; qExpAndSignBit packs the signed quantum exponent over the sign
//! bit. (d38_parse / parseD38Weights / negateOddIndexed land in wave J with the
//! parser.)

const std = @import("std");
const U128 = @import("../primitive/u128.zig").U128;
const arith = @import("../primitive/u128_arith.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const mul_256_128x128 = @import("../primitive/u256_mul.zig").mul_256_128x128;
const d38_finalize = @import("d38_finalize.zig");
const residue = @import("../primitive/residue.zig");

pub const D38 = struct {
    coeffLo64: i64,
    coeffHi64: i64,
    qExpAndSignBit: i32,
};

inline fn packQExpSign(qExp: i64, sign: bool) i32 {
    const q: i32 = @intCast(qExp);
    return @bitCast((@as(u32, @bitCast(q)) << 1) | @as(u32, @intFromBool(sign)));
}

/// From an explicit sign, qExp, and raw coefficient dwords (lo, hi).
pub inline fn d38_fromSignQExp_64x64(sign: bool, qExp: i64, coeffLo64: i64, coeffHi64: i64) D38 {
    return D38{ .coeffLo64 = coeffLo64, .coeffHi64 = coeffHi64, .qExpAndSignBit = packQExpSign(qExp, sign) };
}

/// From a packed qExpAndSignBit field and raw coefficient dwords.
pub inline fn d38_fromQExpAndSignBit_64x64(qExpAndSignBit: i32, coeffLo64: i64, coeffHi64: i64) D38 {
    return D38{ .coeffLo64 = coeffLo64, .coeffHi64 = coeffHi64, .qExpAndSignBit = qExpAndSignBit };
}

pub inline fn d38_qExp(x: D38) i64 {
    return @as(i64, x.qExpAndSignBit >> 1);
}
pub inline fn d38_signBit(x: D38) i64 {
    return @as(i64, x.qExpAndSignBit & 1);
}
pub inline fn d38_signFlag(x: D38) bool {
    return d38_signBit(x) != 0;
}
pub inline fn d38_isZero(x: D38) bool {
    return arith.isZero_bool_128(x.coeffLo64, x.coeffHi64);
}
pub inline fn d38_u128(x: D38) U128 {
    return arith.fromLoHi_128_64x64(x.coeffLo64, x.coeffHi64);
}
pub inline fn d38_digitLen(x: D38) i64 {
    return calc.digitLen_int_128(x.coeffLo64, x.coeffHi64);
}
pub inline fn d38_negated(x: D38) D38 {
    return d38_fromQExpAndSignBit_64x64(x.qExpAndSignBit ^ 1, x.coeffLo64, x.coeffHi64);
}
pub inline fn d38_sciExp(x: D38) i64 {
    return d38_qExp(x) + d38_digitLen(x) - 1;
}

pub const D38_ZERO: D38 = D38{ .coeffLo64 = 0, .coeffHi64 = 0, .qExpAndSignBit = 0 };

pub fn d38_multiply(x: D38, y: D38) D38 {
    const zSign = d38_signFlag(x) != d38_signFlag(y);
    const zExp = d38_qExp(x) + d38_qExp(y);
    const u256v = mul_256_128x128(x.coeffLo64, x.coeffHi64, y.coeffLo64, y.coeffHi64);
    return d38_finalize.d38_finalize_256(zSign, zExp, u256v, residue.RESIDUE_EXACT);
}

pub fn d38_square(x: D38) D38 {
    const zExp = d38_qExp(x) + d38_qExp(x);
    const u256v = mul_256_128x128(x.coeffLo64, x.coeffHi64, x.coeffLo64, x.coeffHi64);
    return d38_finalize.d38_finalize_256(false, zExp, u256v, residue.RESIDUE_EXACT);
}

pub fn d38_fromInt32(n: i64) D38 {
    const mag: u64 = if (n < 0) (~@as(u64, @bitCast(n)) + 1) else @bitCast(n); // |n|
    return d38_fromSignQExp_64x64(n < 0, 0, @bitCast(mag), 0);
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "pack / unpack sign and qExp" {
    const a = d38_fromSignQExp_64x64(true, -1234, 42, 0);
    try expectEqual(@as(i64, -1234), d38_qExp(a));
    try expect(d38_signFlag(a));
    try expectEqual(@as(u128, 42), d38_u128(a).v);
    const b = d38_fromSignQExp_64x64(false, 500, 7, 0);
    try expectEqual(@as(i64, 500), d38_qExp(b));
    try expect(!d38_signFlag(b));
    try expect(d38_signFlag(d38_negated(b)));
}

test "d38 multiply combines sign, exponent, coefficient" {
    // 6e2 * -7e3 = -42e5 → coeff 42, qExp 5, sign negative.
    const x = d38_fromSignQExp_64x64(false, 2, 6, 0);
    const y = d38_fromSignQExp_64x64(true, 3, 7, 0);
    const z = d38_multiply(x, y);
    try expect(d38_signFlag(z));
    try expectEqual(@as(i64, 5), d38_qExp(z));
    try expectEqual(@as(u128, 42), d38_u128(z).v);
}

test "d38 fromInt32 and square" {
    const n = d38_fromInt32(-9);
    try expect(d38_signFlag(n));
    try expectEqual(@as(u128, 9), d38_u128(n).v);
    const sq = d38_square(n); // 81, positive
    try expect(!d38_signFlag(sq));
    try expectEqual(@as(u128, 81), d38_u128(sq).v);
}
