// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! 192-bit-dividend (3x3) recipmul divPow10 kernel (DivPow10RecipMul192WorkOrder.md),
//! pow10 1..77: divPow10_q128res_256_recipmul (D47) one tier down. When the stripped
//! dividend A = x >> (pow10-1) fits 3 limbs (A < 2^191), the reciprocal M also fits 3
//! limbs (m3 == 0, by the N=191 gate), so the recip multiply is a 192x192->384 comba --
//! 9 64x64 macs instead of the 4x4's 16. Everything else (strip, shift, residue
//! classification) is the 256 kernel's tail. Backs the Core div_256_pow10_q128res
//! dispatch when bitLen(x) <= 190 + pow10; the tables are in DivPow10RecipMul192Tables.
//!
//! In Zig: native u192/u384 (D-Z2/D-Z9): the C comba mul384_192x192 collapses to a
//! native widening multiply.

const Quot128Residue = @import("quot128_residue.zig").Quot128Residue;
const residue = @import("residue.zig");
const U128 = @import("u128.zig").U128;
const tables = @import("div_pow10_recipmul192_tables.zig");
const tables256 = @import("div_pow10_recipmul256_tables.zig");
const impossible = @import("../verify.zig").impossible;

inline fn pack256(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64) u256 {
    return (@as(u256, @as(u64, @bitCast(xDw3))) << 192) | (@as(u256, @as(u64, @bitCast(xDw2))) << 128) |
        (@as(u256, @as(u64, @bitCast(xDw1))) << 64) | @as(u256, @as(u64, @bitCast(xDw0)));
}

/// 3x3 recipmul kernel for x / 10^pow10 when the stripped dividend A = x >>
/// (pow10 - 1) fits 3 limbs (A < 2^191), pow10 1..77. A narrowed sibling of the
/// 4x4 divPow10_q128res_256_recipmul: the reciprocal M also fits 3 limbs, so
/// the reciprocal multiply is a 192*192->384 comba, 9 64*64 macs against the
/// 4x4's 16 (PrimitiveLayer.md D52). Same 128-bit quotient and classified
/// residue. Backs Core's div_256_pow10_q128res dispatch when bitLen(x) <= 190 +
/// pow10.
pub fn divPow10_q128res_192_recipmul(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, pow10: i64) Quot128Residue {
    if ((pow10 > 0) and (pow10 <= 77)) {
        const k = pow10;
        const m: u192 = tables.rmp10_192_m(k);
        const s192: u32 = tables.rmp10_192_s192(k); // = S192 − 192, in 1..173

        const x: u256 = pack256(xDw0, xDw1, xDw2, xDw3);

        // Strip k−1 low bits (the 2^(k−1) factor of 10^k); track them as sticky.
        const sh: u8 = @intCast(k - 1); // 0..76
        const a: u256 = x >> sh; // A < 2^191 by the gate
        const alfa_mask: u256 = if (sh == 0) 0 else (@as(u256, 1) << sh) - 1;
        const sticky_alfa = (x & alfa_mask) != 0;

        // P = A · M (384-bit) via a native widening multiply (a fits u192 -> 9 macs).
        const a192: u192 = @truncate(a);
        const p: u384 = @as(u384, a192) * @as(u384, m);

        // quotPlusRound = P >> S192 (= 2q + roundBit).
        const s: u9 = @intCast(s192 + 192); // 193..365
        const quot_plus_round: u384 = p >> s;
        const q: u128 = @truncate(quot_plus_round >> 1);
        const round_bit = (quot_plus_round & 1) != 0;

        // stickyBeta = (P mod 2^S192) >= M.
        const s_mask: u384 = (@as(u384, 1) << s) - 1;
        const sticky_beta = (p & s_mask) >= @as(u384, m);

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
    impossible("divPow10_q128res_192_recipmul: pow10 out of range");
}

const divPow10_q128res_256_recipmul =
    @import("div_pow10_recipmul256.zig").divPow10_q128res_256_recipmul;
