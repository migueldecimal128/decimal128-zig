//! 256-bit division dispatch: fast paths for narrow divisors / narrow dividends,
//! otherwise Möller–Granlund reciprocal division (U256DivMG). The divider behind
//! D128 divide (u256DivResidue_128) and the sqrt/D38 wide-quotient consumers.

const std = @import("std");
const U128 = @import("u128.zig").U128;
const U256 = @import("u256.zig").U256;
const Quot256Rem128 = @import("quot256_rem128.zig").Quot256Rem128;
const Quot128Rem128 = @import("quot128_rem128.zig").Quot128Rem128;
const Quot128Residue = @import("quot128_residue.zig").Quot128Residue;
const divRem_q256r64_256x64 = @import("u256_divrem64.zig").divRem_q256r64_256x64;
const divRem_q128r128_128x128 = @import("u128_divrem.zig").divRem_q128r128_128x128;
const divRem_q128r64_192x64 = @import("u128_divrem.zig").divRem_q128r64_192x64;
const mg = @import("u256_div_mg.zig");
const arith = @import("u128_arith.zig");
const residue = @import("residue.zig");
const verify = @import("../verify.zig").verify;

/// x / y, x % y (256-bit quotient, 128-bit divisor).
pub fn u256DivRem128(x: U256, y: U128) Quot256Rem128 {
    if (y.dw1() == 0) { // divisor fits in 64 bits
        const qr = divRem_q256r64_256x64(x.dw0(), x.dw1(), x.dw2(), x.dw3(), y.dw0());
        return Quot256Rem128.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3, qr.remDw0, 0);
    }
    if (arith.isZero_bool_128(x.dw2(), x.dw3())) { // x fits in 128 bits
        if (arith.cmp_int_128x128(x.dw0(), x.dw1(), y.dw0(), y.dw1()) < 0) {
            return Quot256Rem128.new(0, 0, 0, 0, x.dw0(), x.dw1());
        }
        const qr = divRem_q128r128_128x128(x.dw0(), x.dw1(), y.dw0(), y.dw1());
        return Quot256Rem128.new(qr.quotDw0, qr.quotDw1, 0, 0, qr.remDw0, qr.remDw1);
    }
    // x > 2^128 and y > 2^64: M&G reciprocal divide, full quotient.
    return mg.div_256_128_q256r128_mg(x, y);
}

/// As u256DivRem128, asserting the quotient fits in 128 bits.
pub fn u256DivRem_128(x: U256, y: U128) Quot128Rem128 {
    // The D128 divide path (quotient <= 128 bits by contract) routes a one-word
    // divisor through the 192/64 primitive (D54) and its class-N case
    // (x > 2^128, y > 2^64) through the branch-light 2-step M&G divide;
    // sqrt/D38 reach the wide-quotient loop via u256DivRem128 directly.
    if (y.dw1() == 0) {
        // The 128-bit quotient bound means x.dw3 == 0 and x.dw2 <u y, so two
        // chained 128/64 steps suffice.
        verify((x.dw3() == 0) and (@as(u64, @bitCast(x.dw2())) < @as(u64, @bitCast(y.dw0()))), "quotient exceeds 128 bits");
        const qr = divRem_q128r64_192x64(x.dw0(), x.dw1(), x.dw2(), y.dw0());
        return Quot128Rem128.new(qr.quotDw0, qr.quotDw1, qr.remDw0, 0);
    }
    if (!arith.isZero_bool_128(x.dw2(), x.dw3())) {
        return mg.div_256_128_q128r128_mg(x, y);
    }
    const qr = u256DivRem128(x, y);
    verify((qr.quotDw2 | qr.quotDw3) == 0, "");
    return Quot128Rem128.new(qr.quotDw0, qr.quotDw1, qr.remDw0, qr.remDw1);
}

/// x / y with the discarded remainder's residue (128-bit divisor; quotient fits
/// in 128 bits). The divider behind D128 divide.
pub fn u256DivResidue_128(x: U256, y: U128) Quot128Residue {
    const qr = u256DivRem_128(x, y);
    const res = residue.residueFromRemainderDivisor_128(qr.remDw0, qr.remDw1, y.dw0(), y.dw1());
    return Quot128Residue.new(qr.quotDw0, qr.quotDw1, res);
}

// MARK: - Tests

const expectEqual = std.testing.expectEqual;

fn check(xv: u256, yv: u128) !void {
    const x = U256{ .v = xv };
    const y = U128{ .v = yv };
    const qr = u256DivRem128(x, y);
    const q = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3).v;
    const r = (@as(u128, @as(u64, @bitCast(qr.remDw1))) << 64) | @as(u128, @as(u64, @bitCast(qr.remDw0)));
    try expectEqual(xv / yv, q);
    try expectEqual(xv % yv, r);
}

test "u256DivRem128 across divisor/dividend widths" {
    try check(12345678901234567890, 1000003); // 64-bit divisor
    try check((@as(u256, 1) << 200) + 7, (@as(u128, 1) << 100) + 3); // wide divisor, wide dividend
    try check(500, 999); // x < y (128-bit path, q=0)
    try check((@as(u256, 1) << 130) + 42, (@as(u128, 1) << 70) + 1); // MG path
}

test "u256DivResidue_128 classifies the remainder" {
    // 25 / 10 = 2 rem 5 → HALF.
    const r = u256DivResidue_128(U256{ .v = 25 }, U128{ .v = 10 });
    try expectEqual(@as(i64, 2), r.quotDw0);
    try expectEqual(residue.RESIDUE_HALF, r.residue);
    // 27 / 10 = 2 rem 7 → GT_HALF.
    try expectEqual(residue.RESIDUE_GT_HALF, u256DivResidue_128(U256{ .v = 27 }, U128{ .v = 10 }).residue);
}
