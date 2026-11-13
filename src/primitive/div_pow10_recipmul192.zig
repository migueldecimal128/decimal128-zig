//! 3x3 recipmul kernel for x / 10^pow10 when the stripped dividend
//! A = x>>(pow10-1) fits 3 limbs (A < 2^191), pow10 1..77
//! (DivPow10RecipMul192WorkOrder.md). A narrowed sibling of
//! divPow10_q128res_256_recipmul: the reciprocal M also fits 3 limbs, so the
//! recip multiply is a 192x192->384 product -- 9 64x64 macs vs the 4x4's 16.
//! Backs the Core div_256_pow10_q128res dispatch when bitLen(x) <= 190 + pow10.
//!
//! Native u192/u384 (D-Z2/D-Z9): the C comba mul384_192x192 collapses to a
//! native widening multiply here; strip / shift / residue mirror the 256 kernel.

const std = @import("std");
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
const expectEqual = std.testing.expectEqual;

// Build x = q0·10^pow10 + r0, gate to A = x>>(pow10-1) < 2^191, feed it to the
// 3x3 kernel and confirm the quotient + residue vs exact reference arithmetic
// AND bit-identity with the 4x4 256-kernel (the primary oracle).
fn checkComposed(q0: u128, r0: u128, pow10: i64) !void {
    const divisor: u512 = std.math.pow(u512, 10, @intCast(pow10));
    std.debug.assert(@as(u512, r0) < divisor);
    const x512: u512 = @as(u512, q0) * divisor + @as(u512, r0);
    if ((x512 >> 256) != 0) {
        return; // not a 256-bit dividend; skip
    }
    const x: u256 = @truncate(x512);
    const sh: u8 = @intCast(pow10 - 1);
    if ((x >> sh) >> 191 != 0) {
        return; // A >= 2^191: outside the 3x3 gate
    }
    const dw0: i64 = @bitCast(@as(u64, @truncate(x)));
    const dw1: i64 = @bitCast(@as(u64, @truncate(x >> 64)));
    const dw2: i64 = @bitCast(@as(u64, @truncate(x >> 128)));
    const dw3: i64 = @bitCast(@as(u64, @truncate(x >> 192)));
    const r = divPow10_q128res_192_recipmul(dw0, dw1, dw2, dw3, pow10);
    const q = (@as(u128, @as(u64, @bitCast(r.quotDw1))) << 64) | @as(u128, @as(u64, @bitCast(r.quotDw0)));
    try expectEqual(q0, q);
    const expected: residue.Residue = if (r0 == 0)
        residue.RESIDUE_EXACT
    else if (2 * @as(u512, r0) < divisor)
        residue.RESIDUE_LT_HALF
    else if (2 * @as(u512, r0) == divisor)
        residue.RESIDUE_HALF
    else
        residue.RESIDUE_GT_HALF;
    try expectEqual(expected, r.residue);
    // PRIMARY: bit-identical to the 4x4 256-kernel.
    const r256 = divPow10_q128res_256_recipmul(dw0, dw1, dw2, dw3, pow10);
    try expectEqual(r256.quotDw0, r.quotDw0);
    try expectEqual(r256.quotDw1, r.quotDw1);
    try expectEqual(r256.residue, r.residue);
}

test "recipmul192 quotient and residue vs reference and 4x4" {
    const big: u128 = (@as(u128, 1) << 120) + 1234567;
    var p: i64 = 1;
    while (p <= 77) : (p += 1) {
        const divisor: u512 = std.math.pow(u512, 10, @intCast(p));
        const half: u128 = @truncate(divisor >> 1);
        try checkComposed(big, 0, p);
        try checkComposed(big, 1, p);
        if (half > 0) {
            try checkComposed(big, half, p);
            try checkComposed(big, half + 1, p);
        }
        try checkComposed(12345, @truncate(divisor - 1), p);
    }
}
