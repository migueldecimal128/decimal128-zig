//! The mulPow10 family (PrimitiveLayer.md D4): multiply by 10^pow10, table-driven
//! over the consolidated POW10 store (two-limb and quad regions), dispatching by
//! result width and operand magnitude. Traps where the result must fit.

const std = @import("std");
const U128 = @import("u128.zig").U128;
const U256 = @import("u256.zig").U256;
const tables = @import("primitive_tables.zig");
const arith = @import("u128_arith.zig");
const u256mul = @import("u256_mul.zig");
const digitLen_int_256 = @import("calc_bit_len_digit_len.zig").digitLen_int_256;
const verify = @import("../verify.zig").verify;
const demand = @import("../verify.zig").demand;
const impossible = @import("../verify.zig").impossible;

/// Returns the low 128 bits of x · 10^pow10 (wrapping).
pub fn mulPow10_128_128(xDw0: i64, xDw1: i64, pow10: i64) U128 {
    return arith.mul_128_128x128(xDw0, xDw1, tables.pow10_128_dw0(pow10), tables.pow10_128_dw1(pow10));
}

/// Returns x · 10^pow10 as a U256, trapping where the result must fit.
pub fn mulPow10_256_128(xDw0: i64, xDw1: i64, pow10: i64) U256 {
    if (pow10 <= 38) {
        return u256mul.mul_256_128x128(xDw0, xDw1, tables.pow10_128_dw0(pow10), tables.pow10_128_dw1(pow10));
    } else if (pow10 <= 77) {
        const b = pow10 - 39;
        return u256mul.mul_256_256x128(tables.pow10_256_dw0(b), tables.pow10_256_dw1(b), tables.pow10_256_dw2(b), tables.pow10_256_dw3(b), xDw0, xDw1);
    } else {
        impossible("mulPow10: pow10 exceeds maximum of 77");
    }
}

/// Returns x · 10^pow10, trapping where the result must fit.
pub fn mulPow10_256_256(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, pow10: i64) U256 {
    const hiZero = (xDw2 | xDw3) == 0;
    if (pow10 <= 0) {
        demand(pow10 >= 0, "");
        return U256.new(xDw0, xDw1, xDw2, xDw3);
    }
    if (pow10 <= 19) {
        const p64 = tables.pow10_128_dw0(pow10); // 10^19 < 2^64: high dword is zero
        if (hiZero) {
            return u256mul.mul_256_128x64(xDw0, xDw1, p64);
        }
        return u256mul.mul_256_256x64(xDw0, xDw1, xDw2, xDw3, p64);
    }
    if (pow10 <= 38) {
        const lo = tables.pow10_128_dw0(pow10);
        const hi = tables.pow10_128_dw1(pow10);
        if (hiZero) {
            return u256mul.mul_256_128x128(xDw0, xDw1, lo, hi);
        }
        return u256mul.mul_256_256x128(xDw0, xDw1, xDw2, xDw3, lo, hi);
    }
    if (pow10 <= 77) {
        const b = pow10 - 39;
        if (hiZero) {
            if (xDw1 == 0) {
                return u256mul.mul_256_256x64(tables.pow10_256_dw0(b), tables.pow10_256_dw1(b), tables.pow10_256_dw2(b), tables.pow10_256_dw3(b), xDw0);
            }
            return u256mul.mul_256_256x128(tables.pow10_256_dw0(b), tables.pow10_256_dw1(b), tables.pow10_256_dw2(b), tables.pow10_256_dw3(b), xDw0, xDw1);
        }
        return u256mul.mul_256_256x256(xDw0, xDw1, xDw2, xDw3, tables.pow10_256_dw0(b), tables.pow10_256_dw1(b), tables.pow10_256_dw2(b), tables.pow10_256_dw3(b));
    }
    impossible("mulPow10: pow10 exceeds maximum of 77");
}

/// Returns x · 10^pow10 + addend. Platform-local helper (§3.4); sole consumer is
/// the U256 decimal-text parse. Preconditions: pow10 in [0, 19], result fits 77
/// digits — so the whole thing is one native u256 multiply-add.
pub fn fusedMulPow10Add_256_256x64(x: U256, pow10: i64, addend: u64) U256 {
    demand((pow10 >= 0) and (pow10 <= 19), "fusedMulPow10Add: pow10 outside [0, 19]");
    demand(digitLen_int_256(x.dw0(), x.dw1(), x.dw2(), x.dw3()) + pow10 <= 77, "overflows 77 digits");
    const y: u256 = @as(u256, @as(u64, @bitCast(tables.pow10_128_dw0(pow10)))); // 10^pow10 < 2^64
    return U256{ .v = x.v *% y +% @as(u256, addend) };
}

const expectEqual = std.testing.expectEqual;

test "mulPow10 128 wraps low bits" {
    const r = mulPow10_128_128(7, 0, 3); // 7 * 1000
    try expectEqual(@as(i64, 7000), r.dw0());
    try expectEqual(@as(i64, 0), r.dw1());
}

test "mulPow10 256 across regions" {
    // 3 * 10^40 as U256.
    const r = mulPow10_256_256(3, 0, 0, 0, 40);
    const expect: u256 = 3 * (std.math.pow(u256, 10, 40));
    try expectEqual(expect, r.v);
    // pow10 == 0 is identity.
    const id = mulPow10_256_256(5, 6, 7, 8, 0);
    try expectEqual(U256.new(5, 6, 7, 8).v, id.v);
    // small exponent path (<=19).
    const s = mulPow10_256_128(9, 0, 19);
    try expectEqual(@as(u256, 9 * std.math.pow(u128, 10, 19)), s.v);
}
