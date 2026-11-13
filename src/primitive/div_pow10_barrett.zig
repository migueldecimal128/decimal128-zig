//! The 128-bit exact-remainder Barrett pow10 unit (D20). Divides by 10^k (k in
//! 1..BARRETT_POW10_MAX) returning the full quotient and exact 64-bit remainder.
//! 10^k = 2^k · 5^k: the 2^k part is a shift, the 5^k part is Barrett reduction
//! over the tabulated reciprocals (BARRETT_POW5_MU). Transliterated from C.

const std = @import("std");
const Quot64Rem64 = @import("quot64_rem64.zig").Quot64Rem64;
const Quot128Rem64 = @import("quot128_rem64.zig").Quot128Rem64;
const Quot256Rem64 = @import("quot256_rem64.zig").Quot256Rem64;
const Quot128Residue = @import("quot128_residue.zig").Quot128Residue;
const Quot256Residue = @import("quot256_residue.zig").Quot256Residue;
const U128 = @import("u128.zig").U128;
const U256 = @import("u256.zig").U256;
const barrettStep = @import("barrett_step.zig").divRem_q64r64_64x64x64_mu_barrettStep;
const tables = @import("primitive_tables.zig");
const tier0 = @import("tier0.zig");
const arith = @import("u128_arith.zig");
const u256mod = @import("u256.zig");
const calc = @import("calc_bit_len_digit_len.zig");
const residue = @import("residue.zig");
const verify = @import("../verify.zig").verify;

const MASK54L: i64 = 0x003F_FFFF_FFFF_FFFF;

// Non-trapping left shift matching Swift's `<<` (high bits discarded, no UB): the
// chunk dividends/quotients exceed 2^63, so a signed shift would be undefined.
// The barrettStep treats its dividend as unsigned.
inline fn shl(v: i64, n: i64) i64 {
    return @bitCast(@as(u64, @bitCast(v)) << @intCast(n));
}

inline fn q256r64(q0: i64, q1: i64, q2: i64, q3: i64, r: i64) Quot256Rem64 {
    return Quot256Rem64.new(q0, q1, q2, q3, r);
}

/// Computes x / 10^pow10 with the exact remainder. The 2^k factor is peeled off
/// as a shift (its discarded low bits fold back into the final remainder); the
/// 5^k factor goes through the Barrett kernel.
pub fn divPow10_q128r64_128_barrett(xDw0: i64, xDw1: i64, pow10: i64) Quot128Rem64 {
    const dw0: u64 = @bitCast(xDw0);
    verify(pow10 >= 1, "");
    verify(pow10 <= tables.BARRETT_POW10_MAX, "");
    const loBits = dw0 & ((@as(u64, 1) << @intCast(pow10)) - 1);
    const xShifted = arith.shr_128_128(xDw0, xDw1, pow10);

    const denom = tables.pow5_64(pow10);
    const mu = tables.BARRETT_POW5_MU[@intCast(pow10)];
    const qr = barrett_128_32_mu_q128r64(xShifted.dw0(), xShifted.dw1(), denom, mu);

    const remainder5: u64 = @bitCast(qr.remDw0);
    const remainder10 = (remainder5 << @intCast(pow10)) + loBits;
    return Quot128Rem64.new(qr.quotDw0, qr.quotDw1, @bitCast(remainder10));
}

// Divides a 128-bit dividend by 5^pow5 over 32-bit chunks: three Barrett steps
// fold the high dword and the two 32-bit halves of the low dword, high to low.
fn barrett_128_32_mu_q128r64(xDw0: i64, xDw1: i64, denom: i64, mu: i64) Quot128Rem64 {
    const dwA = tier0.lo32_64(xDw0); // low 32 of dw0
    const dwB = tier0.hi32_64(xDw0); // high 32 of dw0
    const dwG = xDw1;

    const qrG = barrettStep(dwG, denom, mu);
    const qG = qrG.quotDw0;
    const rG = qrG.remDw0;
    const qrB = barrettStep(shl(rG, 32) | dwB, denom, mu);
    const qB = qrB.quotDw0;
    const rB = qrB.remDw0;
    const qrA = barrettStep(shl(rB, 32) | dwA, denom, mu);
    const qA = qrA.quotDw0;
    const rA = qrA.remDw0;

    const q1 = qG;
    const q0 = shl(qB, 32) | qA;
    return Quot128Rem64.new(q0, q1, rA);
}

pub fn divPow10_q128res_128_barrett(xDw0: i64, xDw1: i64, pow10: i64) Quot128Residue {
    verify((pow10 >= 1) and (pow10 <= tables.BARRETT_POW10_MAX), "");
    const qr = divPow10_q128r64_128_barrett(xDw0, xDw1, pow10);
    const res = residue.residueFromRemainderPow10_64(qr.remDw0, pow10);
    return Quot128Residue.new(qr.quotDw0, qr.quotDw1, res);
}

pub fn divPow10_q256res_256_barrett(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, pow10: i64) Quot256Residue {
    verify((pow10 >= 1) and (pow10 <= tables.BARRETT_POW10_MAX), "");
    const qr = divPow10_q256r64_256_barrett(xDw0, xDw1, xDw2, xDw3, pow10);
    const res = residue.residueFromRemainderPow10_64(qr.remDw0, pow10);
    return Quot256Residue.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3, res);
}

/// Computes x / 10^pow10 (256-bit dividend) and the exact remainder: 10^k =
/// 2^k · 5^k, so divide by 2^k (a shift) then by 5^k (Barrett).
pub fn divPow10_q256r64_256_barrett(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, pow10: i64) Quot256Rem64 {
    verify((pow10 >= 1) and (pow10 <= tables.BARRETT_POW10_MAX), "");
    const loBits = xDw0 & ((@as(i64, 1) << @intCast(pow10)) - 1);
    const xShifted = u256mod.shr_256_256(xDw0, xDw1, xDw2, xDw3, pow10);
    const qr = barrett_256_pow5_q256r64(xShifted, pow10);
    const remainder5 = qr.remDw0;
    const remainder10 = shl(remainder5, pow10) | loBits;
    return q256r64(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3, remainder10);
}

// Computes x / 5^pow5 by Barrett reduction, specialized by pow5 and bit length.
fn barrett_256_pow5_q256r64(x: U256, pow5: i64) Quot256Rem64 {
    verify((pow5 >= 1) and (pow5 <= tables.BARRETT_POW10_MAX), "");
    const denom = tables.pow5_64(pow5);
    const mu = tables.BARRETT_POW5_MU[@intCast(pow5)];
    const xBitLen = calc.bitLen_int_256(x.dw0(), x.dw1(), x.dw2(), x.dw3());

    if (xBitLen <= 64) {
        return barrett_64_64_mu_q256r64(x.dw0(), denom, mu);
    }
    if (pow5 <= 4) {
        // Small powers of 5: 54-bit chunks fit (5^4 = 625 leaves headroom).
        if (xBitLen <= 118) {
            return barrett_118_54_mu_q256r64(x, denom, mu);
        }
        if (xBitLen <= 172) {
            return barrett_172_54_mu_q256r64(x, denom, mu);
        }
        if (xBitLen <= 226) {
            return barrett_226_54_mu_q256r64(x, denom, mu);
        }
        return barrett_256_54_mu_q256r64(x, denom, mu);
    }
    // Larger pow5 (>= 5): shrink to 32-bit chunks.
    if (xBitLen <= 128) {
        const lo = arith.fromLoHi_128_64x64(x.dw0(), x.dw1());
        return barrett_128_32_mu_q256r64(lo, denom, mu);
    }
    if (xBitLen <= 192) {
        return barrett_192_32_mu_q256r64(x, denom, mu);
    }
    return barrett_256_32_mu_q256r64(x, denom, mu);
}

fn barrett_64_64_mu_q256r64(dw0: i64, denom: i64, mu: i64) Quot256Rem64 {
    const qr0 = barrettStep(dw0, denom, mu);
    return q256r64(qr0.quotDw0, 0, 0, 0, qr0.remDw0);
}

// MARK: - 256-bit Barrett chunk kernels (D20)

fn barrett_128_32_mu_q256r64(x: U128, denom: i64, mu: i64) Quot256Rem64 {
    const qr = barrett_128_32_mu_q128r64(x.dw0(), x.dw1(), denom, mu);
    return q256r64(qr.quotDw0, qr.quotDw1, 0, 0, qr.remDw0);
}

fn barrett_192_32_mu_q256r64(x: U256, denom: i64, mu: i64) Quot256Rem64 {
    const dwA = tier0.lo32_64(x.dw0());
    const dwB = tier0.hi32_64(x.dw0());
    const dwC = tier0.lo32_64(x.dw1());
    const dwD = tier0.hi32_64(x.dw1());
    const dwG = x.dw2();

    const qrG = barrettStep(dwG, denom, mu);
    const qG = qrG.quotDw0;
    const rG = qrG.remDw0;
    const qrD = barrettStep(shl(rG, 32) | dwD, denom, mu);
    const qD = qrD.quotDw0;
    const rD = qrD.remDw0;
    const qrC = barrettStep(shl(rD, 32) | dwC, denom, mu);
    const qC = qrC.quotDw0;
    const rC = qrC.remDw0;
    const qrB = barrettStep(shl(rC, 32) | dwB, denom, mu);
    const qB = qrB.quotDw0;
    const rB = qrB.remDw0;
    const qrA = barrettStep(shl(rB, 32) | dwA, denom, mu);
    const qA = qrA.quotDw0;
    const rA = qrA.remDw0;

    const q2 = qG;
    const q1 = shl(qD, 32) | qC;
    const q0 = shl(qB, 32) | qA;
    return q256r64(q0, q1, q2, 0, rA);
}

fn barrett_256_32_mu_q256r64(x: U256, denom: i64, mu: i64) Quot256Rem64 {
    const dwA = tier0.lo32_64(x.dw0());
    const dwB = tier0.hi32_64(x.dw0());
    const dwC = tier0.lo32_64(x.dw1());
    const dwD = tier0.hi32_64(x.dw1());
    const dwE = tier0.lo32_64(x.dw2());
    const dwF = tier0.hi32_64(x.dw2());
    const dwG = x.dw3();

    const qrG = barrettStep(dwG, denom, mu);
    const qG = qrG.quotDw0;
    const rG = qrG.remDw0;
    const qrF = barrettStep(shl(rG, 32) | dwF, denom, mu);
    const qF = qrF.quotDw0;
    const rF = qrF.remDw0;
    const qrE = barrettStep(shl(rF, 32) | dwE, denom, mu);
    const qE = qrE.quotDw0;
    const rE = qrE.remDw0;
    const qrD = barrettStep(shl(rE, 32) | dwD, denom, mu);
    const qD = qrD.quotDw0;
    const rD = qrD.remDw0;
    const qrC = barrettStep(shl(rD, 32) | dwC, denom, mu);
    const qC = qrC.quotDw0;
    const rC = qrC.remDw0;
    const qrB = barrettStep(shl(rC, 32) | dwB, denom, mu);
    const qB = qrB.quotDw0;
    const rB = qrB.remDw0;
    const qrA = barrettStep(shl(rB, 32) | dwA, denom, mu);
    const qA = qrA.quotDw0;
    const rA = qrA.remDw0;

    const q3 = qG;
    const q2 = shl(qF, 32) | qE;
    const q1 = shl(qD, 32) | qC;
    const q0 = shl(qB, 32) | qA;
    return q256r64(q0, q1, q2, q3, rA);
}

// MARK: - 54-bit chunk kernels (small pow5)

fn barrett_118_54_mu_q256r64(x: U256, denom: i64, mu: i64) Quot256Rem64 {
    const dwA = x.dw0() & MASK54L;
    const dwG = shl(x.dw1(), 10) | tier0.ushr_64_64(x.dw0(), 54);

    const qrG = barrettStep(dwG, denom, mu);
    const qG = qrG.quotDw0;
    const rG = qrG.remDw0;
    const qrA = barrettStep(shl(rG, 54) | dwA, denom, mu);
    const qA = qrA.quotDw0;
    const rA = qrA.remDw0;

    const q1 = tier0.ushr_64_64(qG, 10);
    const q0 = shl(qG, 54) | qA;
    return q256r64(q0, q1, 0, 0, rA);
}

fn barrett_172_54_mu_q256r64(x: U256, denom: i64, mu: i64) Quot256Rem64 {
    const dwA = x.dw0() & MASK54L;
    const dwB = (shl(x.dw1(), 10) | tier0.ushr_64_64(x.dw0(), 54)) & MASK54L;
    const dwG = shl(x.dw2(), 20) | tier0.ushr_64_64(x.dw1(), 44);

    const qrG = barrettStep(dwG, denom, mu);
    const qG = qrG.quotDw0;
    const rG = qrG.remDw0;
    const qrB = barrettStep(shl(rG, 54) | dwB, denom, mu);
    const qB = qrB.quotDw0;
    const rB = qrB.remDw0;
    const qrA = barrettStep(shl(rB, 54) | dwA, denom, mu);
    const qA = qrA.quotDw0;
    const rA = qrA.remDw0;

    const q2 = tier0.ushr_64_64(qG, 20);
    const q1 = shl(qG, 44) | tier0.ushr_64_64(qB, 10);
    const q0 = shl(qB, 54) | qA;
    return q256r64(q0, q1, q2, 0, rA);
}

fn barrett_226_54_mu_q256r64(x: U256, denom: i64, mu: i64) Quot256Rem64 {
    const dwA = x.dw0() & MASK54L;
    const dwB = (shl(x.dw1(), 10) | tier0.ushr_64_64(x.dw0(), 54)) & MASK54L;
    const dwC = (shl(x.dw2(), 20) | tier0.ushr_64_64(x.dw1(), 44)) & MASK54L;
    const dwG = shl(x.dw3(), 30) | tier0.ushr_64_64(x.dw2(), 34);

    const qrG = barrettStep(dwG, denom, mu);
    const qG = qrG.quotDw0;
    const rG = qrG.remDw0;
    const qrC = barrettStep(shl(rG, 54) | dwC, denom, mu);
    const qC = qrC.quotDw0;
    const rC = qrC.remDw0;
    const qrB = barrettStep(shl(rC, 54) | dwB, denom, mu);
    const qB = qrB.quotDw0;
    const rB = qrB.remDw0;
    const qrA = barrettStep(shl(rB, 54) | dwA, denom, mu);
    const qA = qrA.quotDw0;
    const rA = qrA.remDw0;

    const q3 = tier0.ushr_64_64(qG, 30);
    const q2 = shl(qG, 34) | tier0.ushr_64_64(qC, 20);
    const q1 = shl(qC, 44) | tier0.ushr_64_64(qB, 10);
    const q0 = shl(qB, 54) | qA;
    return q256r64(q0, q1, q2, q3, rA);
}

fn barrett_256_54_mu_q256r64(x: U256, denom: i64, mu: i64) Quot256Rem64 {
    const dwA = x.dw0() & MASK54L;
    const dwB = (shl(x.dw1(), 10) | tier0.ushr_64_64(x.dw0(), 54)) & MASK54L;
    const dwC = (shl(x.dw2(), 20) | tier0.ushr_64_64(x.dw1(), 44)) & MASK54L;
    const dwD = (shl(x.dw3(), 30) | tier0.ushr_64_64(x.dw2(), 34)) & MASK54L;
    const dwG = tier0.ushr_64_64(x.dw3(), 24);

    const qrG = barrettStep(dwG, denom, mu);
    const qG = qrG.quotDw0;
    const rG = qrG.remDw0;
    const qrD = barrettStep(shl(rG, 54) | dwD, denom, mu);
    const qD = qrD.quotDw0;
    const rD = qrD.remDw0;
    const qrC = barrettStep(shl(rD, 54) | dwC, denom, mu);
    const qC = qrC.quotDw0;
    const rC = qrC.remDw0;
    const qrB = barrettStep(shl(rC, 54) | dwB, denom, mu);
    const qB = qrB.quotDw0;
    const rB = qrB.remDw0;
    const qrA = barrettStep(shl(rB, 54) | dwA, denom, mu);
    const qA = qrA.quotDw0;
    const rA = qrA.remDw0;

    const q3 = shl(qG, 24) | tier0.ushr_64_64(qD, 30);
    const q2 = shl(qD, 34) | tier0.ushr_64_64(qC, 20);
    const q1 = shl(qC, 44) | tier0.ushr_64_64(qB, 10);
    const q0 = shl(qB, 54) | qA;
    return q256r64(q0, q1, q2, q3, rA);
}

// MARK: - Residue-classifying entries (D42)

const expectEqual = std.testing.expectEqual;

fn check128(x: u128, pow10: i64) !void {
    const qr = divPow10_q128r64_128_barrett(
        @bitCast(@as(u64, @truncate(x))),
        @bitCast(@as(u64, @truncate(x >> 64))),
        pow10,
    );
    const q = (@as(u128, @as(u64, @bitCast(qr.quotDw1))) << 64) | @as(u128, @as(u64, @bitCast(qr.quotDw0)));
    const divisor = std.math.pow(u128, 10, @intCast(pow10));
    try expectEqual(x / divisor, q);
    try expectEqual(@as(u64, @truncate(x % divisor)), @as(u64, @bitCast(qr.remDw0)));
}

fn check256(x: u256, pow10: i64) !void {
    const qr = divPow10_q256r64_256_barrett(
        @bitCast(@as(u64, @truncate(x))),
        @bitCast(@as(u64, @truncate(x >> 64))),
        @bitCast(@as(u64, @truncate(x >> 128))),
        @bitCast(@as(u64, @truncate(x >> 192))),
        pow10,
    );
    const q = u256mod.U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3).v;
    const divisor = std.math.pow(u256, 10, @intCast(pow10));
    try expectEqual(x / divisor, q);
    try expectEqual(@as(u64, @truncate(x % divisor)), @as(u64, @bitCast(qr.remDw0)));
}

test "barrett 128 exact quotient and remainder" {
    var p: i64 = 1;
    while (p <= tables.BARRETT_POW10_MAX) : (p += 1) {
        try check128(123456789012345678901234567890123456, p);
        try check128((@as(u128, 1) << 120) + 999, p);
        try check128(std.math.pow(u128, 10, 30) + 7, p);
    }
}

test "barrett 256 exact quotient and remainder across bit-length bands" {
    var p: i64 = 1;
    while (p <= tables.BARRETT_POW10_MAX) : (p += 1) {
        try check256((@as(u256, 1) << 60) - 1, p); // <= 64 bits
        try check256((@as(u256, 1) << 118) - 3, p); // 54-bit band
        try check256((@as(u256, 1) << 170) + 5, p); // 172 band
        try check256((@as(u256, 1) << 200) + 11, p); // 192/226 band
        try check256((@as(u256, 1) << 240) + 13, p); // 256 band
    }
}

test "barrett residue entries agree with remainder classification" {
    // 250 / 100 → remainder 50, exactly half of 100.
    const r = divPow10_q128res_128_barrett(250, 0, 2);
    try expectEqual(@as(i64, 2), r.quotDw0);
    try expectEqual(residue.RESIDUE_HALF, r.residue);
}
