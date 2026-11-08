//! D48 — the 48-digit internal extended-precision domain (D48ZigPrototypeWorkOrder.md).
//! Same contract as D38 (round-half-even, no flags, no rounding modes, finite
//! only, no −0, unbounded exponent), 48 digits instead of 38. Coefficient as
//! three dword limbs (D-2); qExpAndSignBit packs the signed quantum exponent over
//! the sign bit. Function bodies compute in native u160/u320.

const std = @import("std");
const d48_finalize = @import("d48_finalize.zig");
const residue = @import("../primitive/residue.zig");
const n320 = @import("../primitive/u320_native.zig");

pub const D48_DIGITS: i64 = 48;

pub const D48 = struct {
    coeffDw0: i64,
    coeffDw1: i64,
    coeffDw2: i64,
    qExpAndSignBit: i32,
};

inline fn packQExpSign(qExp: i64, sign: bool) i32 {
    const q: i32 = @intCast(qExp);
    return @bitCast((@as(u32, @bitCast(q)) << 1) | @as(u32, @intFromBool(sign)));
}

/// From an explicit sign, qExp, and raw coefficient dwords (lo first).
pub inline fn d48_fromSignQExp_64x64x64(sign: bool, qExp: i64, dw0: i64, dw1: i64, dw2: i64) D48 {
    return D48{ .coeffDw0 = dw0, .coeffDw1 = dw1, .coeffDw2 = dw2, .qExpAndSignBit = packQExpSign(qExp, sign) };
}

/// From an explicit sign, qExp, and a native coefficient (< 10^48).
pub inline fn d48_fromSignQExp_160(sign: bool, qExp: i64, coeff: u160) D48 {
    return d48_fromSignQExp_64x64x64(
        sign,
        qExp,
        @bitCast(@as(u64, @truncate(coeff))),
        @bitCast(@as(u64, @truncate(coeff >> 64))),
        @bitCast(@as(u64, @truncate(coeff >> 128))),
    );
}

/// From a packed qExpAndSignBit field and a native coefficient.
pub inline fn d48_fromQExpAndSignBit_160(qExpAndSignBit: i32, coeff: u160) D48 {
    var r = d48_fromSignQExp_160(false, 0, coeff);
    r.qExpAndSignBit = qExpAndSignBit;
    return r;
}

pub inline fn d48_qExp(x: D48) i64 {
    return @as(i64, x.qExpAndSignBit >> 1);
}
pub inline fn d48_signBit(x: D48) i64 {
    return @as(i64, x.qExpAndSignBit & 1);
}
pub inline fn d48_signFlag(x: D48) bool {
    return d48_signBit(x) != 0;
}
pub inline fn d48_u160(x: D48) u160 {
    return @as(u160, @as(u64, @bitCast(x.coeffDw0))) |
        (@as(u160, @as(u64, @bitCast(x.coeffDw1))) << 64) |
        (@as(u160, @as(u64, @bitCast(x.coeffDw2))) << 128);
}
pub inline fn d48_u320(x: D48) u320 {
    return d48_u160(x);
}
pub inline fn d48_isZero(x: D48) bool {
    return (x.coeffDw0 | x.coeffDw1 | x.coeffDw2) == 0;
}
pub inline fn d48_digitLen(x: D48) i64 {
    return n320.digitLen_320(d48_u320(x));
}
pub inline fn d48_negated(x: D48) D48 {
    var r = x;
    r.qExpAndSignBit = x.qExpAndSignBit ^ 1;
    return r;
}
pub inline fn d48_sciExp(x: D48) i64 {
    return d48_qExp(x) + d48_digitLen(x) - 1;
}

pub const D48_ZERO: D48 = D48{ .coeffDw0 = 0, .coeffDw1 = 0, .coeffDw2 = 0, .qExpAndSignBit = 0 };

pub fn d48_multiply(x: D48, y: D48) D48 {
    const zSign = d48_signFlag(x) != d48_signFlag(y);
    const zExp = d48_qExp(x) + d48_qExp(y);
    const p = d48_u320(x) * d48_u320(y);
    return d48_finalize.d48_finalize_320(zSign, zExp, p, residue.RESIDUE_EXACT);
}

pub fn d48_square(x: D48) D48 {
    const zExp = d48_qExp(x) + d48_qExp(x);
    const p = d48_u320(x) * d48_u320(x);
    return d48_finalize.d48_finalize_320(false, zExp, p, residue.RESIDUE_EXACT);
}

pub fn d48_fromInt32(n: i64) D48 {
    const mag: u64 = if (n < 0) (~@as(u64, @bitCast(n)) + 1) else @bitCast(n); // |n|
    return d48_fromSignQExp_160(n < 0, 0, mag);
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "d48 pack / unpack sign, qExp, three limbs" {
    const big: u160 = std.math.pow(u160, 10, 48) - 1; // 48 nines, top limb in use
    const a = d48_fromSignQExp_160(true, -1234, big);
    try expectEqual(@as(i64, -1234), d48_qExp(a));
    try expect(d48_signFlag(a));
    try expectEqual(big, d48_u160(a));
    try expectEqual(@as(i64, 48), d48_digitLen(a));
    try expect(!d48_signFlag(d48_negated(a)));
    try expect(d48_isZero(D48_ZERO));
}

test "d48 multiply keeps exact products, rounds wide ones" {
    // 6e2 * -7e3 = -42e5.
    const z = d48_multiply(d48_fromSignQExp_160(false, 2, 6), d48_fromSignQExp_160(true, 3, 7));
    try expect(d48_signFlag(z));
    try expectEqual(@as(i64, 5), d48_qExp(z));
    try expectEqual(@as(u160, 42), d48_u160(z));
    // (10^48 - 1)^2 = 10^96 - 2·10^48 + 1 → 48 nines then 8, rounds to 99..98 (48 digits).
    const n = d48_fromSignQExp_160(false, 0, std.math.pow(u160, 10, 48) - 1);
    const sq = d48_square(n);
    try expectEqual(@as(i64, 48), d48_digitLen(sq));
    try expectEqual(@as(i64, 48), d48_qExp(sq));
    try expectEqual(std.math.pow(u160, 10, 48) - 2, d48_u160(sq));
}

test "d48 fromInt32" {
    const n = d48_fromInt32(-9);
    try expect(d48_signFlag(n));
    try expectEqual(@as(u160, 9), d48_u160(n));
}
