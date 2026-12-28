// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Tier 0 (PrimitiveLayer.md Section 3.2): the irreducible scalar operations. Dword
//! operands cross the uniform API as signed i64 (the JVM's 64-bit contract); the u op
//! prefix marks the unsigned semantics the bodies apply via bit-pattern
//! reinterpretation (D11).
//!
//! In Zig: @bitCast between i64 and u64 is the zero-cost reinterpretation; widening to
//! u128 always goes through u64, so the sign bit is never extended.

const verify = @import("../verify.zig").verify;

/// High 64 bits of the unsigned 64*64 product.
pub inline fn umulHi_64_64x64(a: i64, b: i64) i64 {
    const p: u128 = @as(u128, @as(u64, @bitCast(a))) * @as(u128, @as(u64, @bitCast(b)));
    return @bitCast(@as(u64, @truncate(p >> 64)));
}

/// Unsigned 64/64 quotient.
pub inline fn udiv_64_64x64(a: i64, b: i64) i64 {
    return @bitCast(@as(u64, @bitCast(a)) / @as(u64, @bitCast(b)));
}

/// Unsigned 64/64 remainder.
pub inline fn urem_64_64x64(a: i64, b: i64) i64 {
    return @bitCast(@as(u64, @bitCast(a)) % @as(u64, @bitCast(b)));
}

/// -1/0/+1 unsigned compare.
pub inline fn ucmp_int_64x64(a: i64, b: i64) i64 {
    const ua = @as(u64, @bitCast(a));
    const ub = @as(u64, @bitCast(b));
    return if (ua < ub) -1 else if (ua == ub) 0 else 1;
}

/// Leading zero count; `clz_int_64(0) == 64`.
pub inline fn clz_int_64(a: i64) i64 {
    return @clz(@as(u64, @bitCast(a)));
}

/// Logical right shift; `n` in `0..<64`.
pub inline fn ushr_64_64(a: i64, n: i64) i64 {
    verify((n >= 0) and (n < 64), "");
    return @bitCast(@as(u64, @bitCast(a)) >> @intCast(n));
}

/// High 32 bits of a dword, zero-extended (the value occupies bits 0..<32).
pub inline fn hi32_64(dw: i64) i64 {
    return @bitCast(@as(u64, @bitCast(dw)) >> 32);
}

/// Low 32 bits of a dword, zero-extended.
pub inline fn lo32_64(dw: i64) i64 {
    return @bitCast(@as(u64, @bitCast(dw)) & 0xFFFF_FFFF);
}
