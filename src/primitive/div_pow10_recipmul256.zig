//! Single reciprocal-multiply kernel for x / 10^pow10 (256-bit dividend,
//! coefficient > 128 bits), pow10 1..77, returning the 128-bit quotient +
//! classified residue (PrimitiveLayer.md D47) — D45's 128-bit recipmul one tier
//! up. Backs the Core div_256_pow10_q128res dispatch for the hi != 0 case.
//!
//! Native u256/u512 (D-Z2/D-Z9): strip k−1 low bits of the dividend (the 2^(k−1)
//! factor of 10^k), multiply by the 5^k reciprocal M into a native 512-bit
//! product, shift right by S = s256 + 256, classify the residue. Stripping one
//! bit short of 2^k keeps the half-ulp bit as the product LSB. The C comba
//! mul512_256x256 collapses to a native widening multiply here.

const std = @import("std");
const Quot128Residue = @import("quot128_residue.zig").Quot128Residue;
const residue = @import("residue.zig");
const U128 = @import("u128.zig").U128;
const tables = @import("div_pow10_recipmul256_tables.zig");
const impossible = @import("../verify.zig").impossible;

inline fn pack256(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64) u256 {
    return (@as(u256, @as(u64, @bitCast(xDw3))) << 192) | (@as(u256, @as(u64, @bitCast(xDw2))) << 128) |
        (@as(u256, @as(u64, @bitCast(xDw1))) << 64) | @as(u256, @as(u64, @bitCast(xDw0)));
}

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

const expectEqual = std.testing.expectEqual;

// Build x = q0·10^pow10 + r0, feed it to the kernel, and confirm the quotient
// (q0) and the residue classification against exact reference arithmetic.
fn checkComposed(q0: u128, r0: u128, pow10: i64) !void {
    const divisor: u512 = std.math.pow(u512, 10, @intCast(pow10));
    std.debug.assert(@as(u512, r0) < divisor);
    const x512: u512 = @as(u512, q0) * divisor + @as(u512, r0);
    if ((x512 >> 256) != 0) {
        return; // not a 256-bit dividend; skip
    }
    const x: u256 = @truncate(x512);
    const r = divPow10_q128res_256_recipmul(
        @bitCast(@as(u64, @truncate(x))),
        @bitCast(@as(u64, @truncate(x >> 64))),
        @bitCast(@as(u64, @truncate(x >> 128))),
        @bitCast(@as(u64, @truncate(x >> 192))),
        pow10,
    );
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
}

test "recipmul256 quotient and residue vs reference" {
    const big: u128 = (@as(u128, 1) << 120) + 1234567;
    var p: i64 = 1;
    while (p <= 77) : (p += 1) {
        const divisor: u512 = std.math.pow(u512, 10, @intCast(p));
        const half: u128 = @truncate(divisor >> 1); // may be 0 for p==0; p>=1 here
        try checkComposed(big, 0, p); // exact
        try checkComposed(big, 1, p); // just above zero
        if (half > 0) {
            try checkComposed(big, half, p); // near/at half
            try checkComposed(big, half + 1, p);
        }
        try checkComposed(12345, @truncate(divisor - 1), p); // just below next
    }
}
