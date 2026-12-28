// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! 256-bit division dispatch: fast paths for narrow divisors and narrow dividends,
//! otherwise Moller-Granlund reciprocal division (U256DivMG). The divider behind the
//! D128 divide (u256DivResidue_128) and the sqrt wide-quotient consumer.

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

/// Returns `(x / y, x % y)`.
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
    // sqrt reaches the wide-quotient loop via u256DivRem128 directly.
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

/// x / y with the residue of the discarded remainder (128-bit divisor; the
/// quotient fits in 128 bits). The divider behind D128 divide.
pub fn u256DivResidue_128(x: U256, y: U128) Quot128Residue {
    const qr = u256DivRem_128(x, y);
    const res = residue.residueFromRemainderDivisor_128(qr.remDw0, qr.remDw1, y.dw0(), y.dw1());
    return Quot128Residue.new(qr.quotDw0, qr.quotDw1, res);
}
