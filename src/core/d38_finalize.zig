//! Round a (sign, qExp, coefficient, residue) into a 38-digit D38 (round-half-
//! even). The D38 equivalent of finalize_128/256.

const std = @import("std");
const d38mod = @import("d38.zig");
const D38 = d38mod.D38;
const U128 = @import("../primitive/u128.zig").U128;
const U256 = @import("../primitive/u256.zig").U256;
const arith = @import("../primitive/u128_arith.zig");
const tables = @import("../primitive/primitive_tables.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const div1e1_q128res_128_magic = @import("../primitive/div_magic.zig").div1e1_q128res_128_magic;
const div_pow10 = @import("div_pow10.zig");
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const verify = @import("../verify.zig").verify;

inline fn roundsHalfEven(res: Residue, lowDw0: i64) bool {
    return (res == residue.RESIDUE_GT_HALF) or ((res == residue.RESIDUE_HALF) and ((lowDw0 & 1) != 0));
}

fn d38_scaleDownTail(sign: bool, qExp: i64, u128Dw0: i64, u128Dw1: i64, res: Residue) D38 {
    const roundUp: i64 = if (roundsHalfEven(res, u128Dw0)) 1 else 0;
    const candidate = arith.add_128_128x128(u128Dw0, u128Dw1, roundUp, 0);
    if (tables.cmp_int_128x128_pow10(candidate.dw0(), candidate.dw1(), 38) < 0) {
        if (arith.isZero_bool_128(candidate.dw0(), candidate.dw1())) {
            return d38mod.D38_ZERO;
        }
        return d38mod.d38_fromSignQExp_64x64(sign, qExp, candidate.dw0(), candidate.dw1());
    }
    // Round pushed us to == 10^38: scale down by 10 (exact).
    verify(tables.cmp_int_128x128_pow10(candidate.dw0(), candidate.dw1(), 38) == 0, "");
    return d38mod.d38_fromSignQExp_64x64(sign, qExp + 1, tables.pow10_128_dw0(37), tables.pow10_128_dw1(37));
}

pub fn d38_finalize_128(sign: bool, qExp: i64, u128v: U128, res: Residue) D38 {
    if (tables.cmp_int_128x128_pow10(u128v.dw0(), u128v.dw1(), 38) < 0) {
        const roundUp: i64 = if (roundsHalfEven(res, u128v.dw0())) 1 else 0;
        const rounded = arith.add_128_128x128(u128v.dw0(), u128v.dw1(), roundUp, 0);
        if (arith.isZero_bool_128(rounded.dw0(), rounded.dw1())) {
            return d38mod.D38_ZERO;
        }
        if (tables.cmp_int_128x128_pow10(rounded.dw0(), rounded.dw1(), 38) < 0) {
            return d38mod.d38_fromSignQExp_64x64(sign, qExp, rounded.dw0(), rounded.dw1());
        }
        verify(tables.cmp_int_128x128_pow10(rounded.dw0(), rounded.dw1(), 38) == 0, "");
        return d38mod.d38_fromSignQExp_64x64(sign, qExp + 1, tables.pow10_128_dw0(37), tables.pow10_128_dw1(37));
    }
    // u128v >= 10^38: scale down by 10, merging residues.
    const qr = div1e1_q128res_128_magic(u128v.dw0(), u128v.dw1());
    const totalResidue = residue.residueMerge(qr.residue, res);
    return d38_scaleDownTail(sign, qExp + 1, qr.quotDw0, qr.quotDw1, totalResidue);
}

pub fn d38_finalize_256(sign: bool, qExp: i64, u256v: U256, res: Residue) D38 {
    if (arith.isZero_bool_128(u256v.dw2(), u256v.dw3())) { // hi == 0
        return d38_finalize_128(sign, qExp, U128{ .v = u256v.lo() }, res);
    }
    const digitLen = calc.digitLen_int_256(u256v.dw0(), u256v.dw1(), u256v.dw2(), u256v.dw3());
    const qDelta = digitLen - 38;
    verify(qDelta > 0, "");
    const qr = div_pow10.div_256_pow10_q128res(u256v, qDelta);
    const totalResidue = residue.residueMerge(qr.residue, res);
    return d38_scaleDownTail(sign, qExp + qDelta, qr.quotDw0, qr.quotDw1, totalResidue);
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "d38_finalize_128 keeps <= 38-digit exact values" {
    const c = U128{ .v = std.math.pow(u128, 10, 38) - 1 }; // 38 nines
    const d = d38_finalize_128(false, 3, c, residue.RESIDUE_EXACT);
    try expectEqual(c.v, d38mod.d38_u128(d).v);
    try expectEqual(@as(i64, 3), d38mod.d38_qExp(d));
}

test "finalize38 rounds a 39-digit coefficient to 38 half-even" {
    // 10^38 exactly (39 digits) → scales to 10^37, qExp+1.
    const c = U128{ .v = std.math.pow(u128, 10, 38) };
    const d = d38_finalize_128(false, 0, c, residue.RESIDUE_EXACT);
    try expectEqual(std.math.pow(u128, 10, 37), d38mod.d38_u128(d).v);
    try expectEqual(@as(i64, 1), d38mod.d38_qExp(d));
}

test "d38_finalize_256 reduces a wide product" {
    // (10^30)^2 = 10^60, 61 digits → 38-digit round-half-even.
    const p = mul30sq();
    const d = d38_finalize_256(false, 0, p, residue.RESIDUE_EXACT);
    // 10^60 truncated to 38 digits = 10^37, qExp = 60-37 = 23.
    try expectEqual(std.math.pow(u128, 10, 37), d38mod.d38_u128(d).v);
    try expectEqual(@as(i64, 23), d38mod.d38_qExp(d));
}

fn mul30sq() U256 {
    const x: u128 = std.math.pow(u128, 10, 30);
    return @import("../primitive/u256_mul.zig").mul_256_128x128(
        @bitCast(@as(u64, @truncate(x))),
        @bitCast(@as(u64, @truncate(x >> 64))),
        @bitCast(@as(u64, @truncate(x))),
        @bitCast(@as(u64, @truncate(x >> 64))),
    );
}
