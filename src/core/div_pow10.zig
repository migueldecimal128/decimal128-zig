//! Core dispatch over the divPow10 strategies, selected by pow10 and dividend
//! digit length. Returns the 128-bit (or 256-bit) quotient and the residue of
//! the digits shifted out to the right. A single reciprocal-multiply kernel
//! covers pow10 2..38 (128-bit) / 1..77 (256-bit) uniformly (D45/D47); pow10 == 1
//! keeps the divide-by-10 magic; the 256→256 q256res chunk loop uses Barrett.

const std = @import("std");
const U128 = @import("../primitive/u128.zig").U128;
const U256 = @import("../primitive/u256.zig").U256;
const Quot128Residue = @import("../primitive/quot128_residue.zig").Quot128Residue;
const Quot256Residue = @import("../primitive/quot256_residue.zig").Quot256Residue;
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const div1e1_q128res_128_magic = @import("../primitive/div_magic.zig").div1e1_q128res_128_magic;
const divPow10_q128res_128_recipmul = @import("../primitive/div_pow10_recipmul128.zig").divPow10_q128res_128_recipmul;
const divPow10_q128res_256_recipmul = @import("../primitive/div_pow10_recipmul256.zig").divPow10_q128res_256_recipmul;
const divPow10_q128res_192_recipmul = @import("../primitive/div_pow10_recipmul192.zig").divPow10_q128res_192_recipmul;
const bitLen_int_256 = @import("../primitive/calc_bit_len_digit_len.zig").bitLen_int_256;
const barrett = @import("../primitive/div_pow10_barrett.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const isZero_bool_128 = @import("../primitive/u128_arith.zig").isZero_bool_128;
const tables = @import("../primitive/primitive_tables.zig");
const verify = @import("../verify.zig").verify;
const impossible = @import("../verify.zig").impossible;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}

/// Tolerant entry point: pow10 in 0..13000, any relation to digitLen.
pub fn div_128_pow10_checked_q128res(x: U128, pow10: i64) Quot128Residue {
    verify((pow10 >= 0) and (pow10 <= 13000), "");
    if (pow10 == 0) {
        return Quot128Residue.new(x.dw0(), x.dw1(), residue.RESIDUE_EXACT);
    }
    const digitLen = calc.digitLen_int_128(x.dw0(), x.dw1());
    if (pow10 < digitLen) {
        return div_128_pow10_q128res(x, pow10);
    }
    var res: Residue = undefined;
    if (pow10 > digitLen) {
        res = if (digitLen > 0) residue.RESIDUE_LT_HALF else residue.RESIDUE_EXACT;
    } else { // pow10 == digitLen
        res = residue.residueFromDecadeWithDigitLen_128(x.dw0(), x.dw1(), digitLen);
    }
    return Quot128Residue.new(0, 0, res);
}

/// Requires 1 <= pow10 < digitLen(x).
pub fn div_128_pow10_q128res(x: U128, pow10: i64) Quot128Residue {
    verify((pow10 >= 1) and (pow10 < calc.digitLen_int_128(x.dw0(), x.dw1())), "");
    // pow10 == 1 keeps the divide-by-10 magic (single-digit residue lookup); the
    // reciprocal-multiply kernel covers 2..38 uniformly.
    if (pow10 == 1) {
        return div1e1_q128res_128_magic(x.dw0(), x.dw1());
    }
    return divPow10_q128res_128_recipmul(x.dw0(), x.dw1(), pow10);
}

pub fn div_256_pow10_checked_q256res(x: U256, pow10: i64) Quot256Residue {
    verify((pow10 >= 0) and (pow10 <= 19000), "");
    if (pow10 == 0) {
        return Quot256Residue.new(x.dw0(), x.dw1(), x.dw2(), x.dw3(), residue.RESIDUE_EXACT);
    }
    const digitLen = calc.digitLen_int_256(x.dw0(), x.dw1(), x.dw2(), x.dw3());
    if (pow10 < digitLen) {
        // Fast path: when the quotient fits 128 bits, use the single-shot
        // recipmul kernel and widen to Quot256Residue with a zero high half.
        if (digitLen - pow10 <= 34) {
            const qr = div_256_pow10_q128res(x, pow10);
            return Quot256Residue.new(qr.quotDw0, qr.quotDw1, 0, 0, qr.residue);
        }
        return div_256_pow10_q256res(x, pow10);
    }
    var res: Residue = undefined;
    if (pow10 > digitLen) {
        res = if (digitLen > 0) residue.RESIDUE_LT_HALF else residue.RESIDUE_EXACT;
    } else {
        res = residue.residueFromDecadeWithDigitLen_256(x, digitLen);
    }
    return Quot256Residue.new(0, 0, 0, 0, res);
}

// MARK: - 256-bit dispatch

pub fn div_256_pow10_q256res(x: U256, pow10: i64) Quot256Residue {
    var pow10Remaining = pow10;
    var totalResidue: Residue = residue.RESIDUE_EXACT;
    var quotient = x;
    while ((pow10Remaining > 0) and !isZero_bool_128(quotient.dw2(), quotient.dw3())) {
        const chunk = imin(pow10Remaining, tables.BARRETT_POW10_MAX);
        const qr = barrett.divPow10_q256res_256_barrett(quotient.dw0(), quotient.dw1(), quotient.dw2(), quotient.dw3(), chunk);
        totalResidue = residue.residueMerge(qr.residue, totalResidue);
        quotient = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
        pow10Remaining -= chunk;
    }
    while (pow10Remaining > 0) {
        verify(isZero_bool_128(quotient.dw2(), quotient.dw3()), "");
        const chunk = imin(pow10Remaining, tables.BARRETT_POW10_MAX);
        const qr = barrett.divPow10_q128res_128_barrett(quotient.dw0(), quotient.dw1(), chunk);
        totalResidue = residue.residueMerge(qr.residue, totalResidue);
        quotient = U256.new(qr.quotDw0, qr.quotDw1, 0, 0);
        pow10Remaining -= chunk;
    }
    return Quot256Residue.new(quotient.dw0(), quotient.dw1(), quotient.dw2(), quotient.dw3(), totalResidue);
}

pub fn div_256_pow10_q128res(x: U256, pow10: i64) Quot128Residue {
    if (pow10 == 0) {
        if (!isZero_bool_128(x.dw2(), x.dw3())) {
            impossible("div_256_pow10_q128res: pow10 == 0 quotient overflows U128");
        }
        return Quot128Residue.new(x.dw0(), x.dw1(), residue.RESIDUE_EXACT);
    }
    if (isZero_bool_128(x.dw2(), x.dw3())) {
        return div_128_pow10_q128res(U128{ .v = x.lo() }, pow10);
    }
    // 3x3 fast path: when the stripped dividend A = x>>(pow10-1) fits 3 limbs
    // (A < 2^191) the reciprocal also fits 3 limbs, so the recip multiply is a
    // 192x192 product -- 9 macs vs the 4x4's 16 (DivPow10RecipMul192WorkOrder.md).
    // aBits(A) = bitLen(x)-(pow10-1), so A < 2^191  <=>  bitLen(x) <= 190 + pow10.
    if (bitLen_int_256(x.dw0(), x.dw1(), x.dw2(), x.dw3()) <= 190 + pow10) {
        return divPow10_q128res_192_recipmul(x.dw0(), x.dw1(), x.dw2(), x.dw3(), pow10);
    }
    // A single reciprocal-multiply kernel (D47) covers the whole 256-bit-dividend
    // q128res range pow10 1..77.
    return divPow10_q128res_256_recipmul(x.dw0(), x.dw1(), x.dw2(), x.dw3(), pow10);
}

// MARK: - Tests

const expectEqual = std.testing.expectEqual;

fn expectedResidue(rem: u256, divisor: u256) Residue {
    if (rem == 0) {
        return residue.RESIDUE_EXACT;
    }
    if (2 * rem < divisor) {
        return residue.RESIDUE_LT_HALF;
    }
    if (2 * rem == divisor) {
        return residue.RESIDUE_HALF;
    }
    return residue.RESIDUE_GT_HALF;
}

test "div_128 checked: quotient + residue vs reference across pow10 relations" {
    const x: u128 = 123456789012345678; // 18 digits
    const xu = U128{ .v = x };
    var p: i64 = 0;
    while (p <= 22) : (p += 1) {
        const r = div_128_pow10_checked_q128res(xu, p);
        const q = (@as(u128, @as(u64, @bitCast(r.quotDw1))) << 64) | @as(u128, @as(u64, @bitCast(r.quotDw0)));
        const divisor = std.math.pow(u128, 10, @intCast(p));
        try expectEqual(x / divisor, q);
        try expectEqual(expectedResidue(x % divisor, divisor), r.residue);
    }
}

test "div_256 q128res reduces a wide product to <=128-bit quotient" {
    // x ~ 2^200; divide by 10^p so the quotient fits 128 bits, compare to native.
    const x: u256 = (@as(u256, 1) << 200) + 987654321;
    const xu = U256{ .v = x };
    var p: i64 = 20; // large enough that x/10^p < 2^128 (10^20 ~ 2^66, x ~ 2^200 → q ~ 2^134 still >128)
    while (p <= 40) : (p += 1) {
        const divisor = std.math.pow(u256, 10, @intCast(p));
        if ((x / divisor) >> 128 != 0) {
            continue; // only where the quotient fits
        }
        const r = div_256_pow10_q128res(xu, p);
        const q = (@as(u128, @as(u64, @bitCast(r.quotDw1))) << 64) | @as(u128, @as(u64, @bitCast(r.quotDw0)));
        try expectEqual(@as(u128, @truncate(x / divisor)), q);
        try expectEqual(expectedResidue(x % divisor, divisor), r.residue);
    }
}

test "div_256 checked q256res chunk loop vs reference" {
    const x: u256 = (@as(u256, 1) << 160) + 424242424242; // ~49 digits
    const xu = U256{ .v = x };
    const cases = [_]i64{ 0, 1, 5, 13, 14, 26, 30 };
    for (cases) |p| {
        const r = div_256_pow10_checked_q256res(xu, p);
        const q = U256.new(r.quotDw0, r.quotDw1, r.quotDw2, r.quotDw3).v;
        const divisor = std.math.pow(u256, 10, @intCast(p));
        try expectEqual(x / divisor, q);
        try expectEqual(expectedResidue(x % divisor, divisor), r.residue);
    }
}

test "checked entries handle pow10 >= digitLen" {
    // pow10 > digitLen → quotient 0, residue LT_HALF (nonzero dividend).
    const small = U128{ .v = 5 };
    const r = div_128_pow10_checked_q128res(small, 10);
    try expectEqual(@as(i64, 0), r.quotDw0);
    try expectEqual(residue.RESIDUE_LT_HALF, r.residue);
    // pow10 == digitLen → decade residue (5 is exactly half of 10 → HALF).
    const r2 = div_128_pow10_checked_q128res(small, 1);
    try expectEqual(@as(i64, 0), r2.quotDw0);
    try expectEqual(residue.RESIDUE_HALF, r2.residue);
    // 7 with divisor 10: 2*7 > 10 → GT_HALF.
    const seven = U128{ .v = 7 };
    try expectEqual(residue.RESIDUE_GT_HALF, div_128_pow10_checked_q128res(seven, 1).residue);
}
