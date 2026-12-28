// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! 256-bit-dividend recipmul divPow10 kernel (PrimitiveLayer.md D47), pow10 1..77,
//! returning the 128-bit quotient and a classified residue: divPow10_q128res_128_recipmul
//! (D45) one tier up. Strip k-1 low bits (the 2^(k-1) factor of 10^k), multiply the U256
//! dividend by the 5^k reciprocal M (<= 256 bits) into a 512-bit product, shift right by
//! S = s256 + 256, classify the residue. M = ceil(2^S / 5^k); stripping one bit short of
//! 2^k keeps the half-ulp bit as the product LSB. Backs the Core div_256_pow10_q128res
//! dispatch for coefficients wider than 128 bits; the tables are in
//! DivPow10RecipMul256Tables.
//!
//! In Zig: native u256/u512 (D-Z2/D-Z9): the C comba mul512_256x256 collapses to a
//! native widening multiply.

const Quot128Residue = @import("quot128_residue.zig").Quot128Residue;
const residue = @import("residue.zig");
const U128 = @import("u128.zig").U128;
const tables = @import("div_pow10_recipmul256_tables.zig");
const impossible = @import("../verify.zig").impossible;

inline fn pack256(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64) u256 {
    return (@as(u256, @as(u64, @bitCast(xDw3))) << 192) | (@as(u256, @as(u64, @bitCast(xDw2))) << 128) |
        (@as(u256, @as(u64, @bitCast(xDw1))) << 64) | @as(u256, @as(u64, @bitCast(xDw0)));
}

/// Dword accessors over the single interleaved RMP10_256_M table (D50); dw0..dw3
/// are the four 64-bit dwords of M in ascending significance. Mirrors
/// pow10_256_dw*.
pub inline fn rmp10_256_dw0(k: i64) i64 {
    return @bitCast(@as(u64, @truncate(tables.rmp10_256_m(k))));
}
pub inline fn rmp10_256_dw1(k: i64) i64 {
    return @bitCast(@as(u64, @truncate(tables.rmp10_256_m(k) >> 64)));
}
pub inline fn rmp10_256_dw2(k: i64) i64 {
    return @bitCast(@as(u64, @truncate(tables.rmp10_256_m(k) >> 128)));
}
pub inline fn rmp10_256_dw3(k: i64) i64 {
    return @bitCast(@as(u64, @truncate(tables.rmp10_256_m(k) >> 192)));
}

/// Single reciprocal-multiply kernel for x / 10^pow10 (256-bit dividend,
/// coefficient above 128 bits), pow10 1..77, returning the 128-bit quotient and
/// the classified residue. One 256*256->512 multiply plus a shift, uniform
/// across the whole range (PrimitiveLayer.md D47). Backs Core's
/// div_256_pow10_q128res dispatch when the high half is nonzero.
pub fn divPow10_q128res_256_recipmul(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, pow10: i64) Quot128Residue {
    if ((pow10 > 0) and (pow10 <= 77)) {
        const k = pow10;
        const m: u256 = tables.rmp10_256_m(k);
        const s256: u32 = tables.rmp10_256_s256(k); // = S − 256, in 0..127

        const x: u256 = pack256(xDw0, xDw1, xDw2, xDw3);

        // Strip k−1 low bits (the 2^(k−1) factor of 10^k); track them as sticky.
        const sh: u8 = @intCast(k - 1); // 0..76
        const a: u256 = x >> sh;
        const alfa_mask: u256 = if (sh == 0) 0 else (@as(u256, 1) << sh) - 1;
        const sticky_alfa = (x & alfa_mask) != 0;

        // P = A · M (512-bit) via a native widening multiply.
        const p: u512 = @as(u512, a) * @as(u512, m);

        // quotPlusRound = P >> S (= 2q + roundBit, < 2^129).
        const s: u9 = @intCast(s256 + 256); // 256..383
        const quot_plus_round: u512 = p >> s;
        const q: u128 = @truncate(quot_plus_round >> 1);
        const round_bit = (quot_plus_round & 1) != 0;

        // stickyBeta = (P mod 2^S) >= M.
        const s_mask: u512 = (@as(u512, 1) << s) - 1;
        const sticky_beta = (p & s_mask) >= @as(u512, m);

        const sticky = sticky_alfa or sticky_beta;

        const res: residue.Residue = if (round_bit and sticky)
            residue.RESIDUE_GT_HALF
        else if (round_bit)
            residue.RESIDUE_HALF
        else if (sticky)
            residue.RESIDUE_LT_HALF
        else
            residue.RESIDUE_EXACT;

        return Quot128Residue.from_quot(U128{ .v = q }, res);
    }
    impossible("divPow10_q128res_256_recipmul: pow10 out of range");
}
