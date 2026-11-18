//! 256÷64 → 256-bit quotient, 64-bit remainder (PrimitiveLayer.md §4.2).
//!
//! Zig has a native `u128`, so every per-limb `(r : x_i) / y` step is a single
//! native 128÷64 divide — correct for all divisor widths (each running remainder
//! r < y, so the joined 128-bit dividend's quotient fits 64 bits). The
//! Möller–Granlund reciprocal fast-path (C's 33–64-bit arm, replacing four
//! serial divides with reciprocal-multiplies) is a wave-5 perf refinement layered
//! on ReciprocalDivMG; it does not change results.

const std = @import("std");
const Quot256Rem64 = @import("quot256_rem64.zig").Quot256Rem64;
const U256 = @import("u256.zig").U256;
const impossible = @import("../verify.zig").impossible;

inline fn u64c(dw: i64) u64 {
    return @bitCast(dw);
}

/// Returns `(x / y0, x % y0)` -- the simple-division unit
/// (PrimitiveLayer.md D3, Section 4.4), full 256/64 quotient and 64-bit
/// remainder, divisor nonzero.
pub fn divRem_q256r64_256x64(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, y0: i64) Quot256Rem64 {
    const y: u64 = u64c(y0);
    if (y == 0) {
        impossible("division by zero");
    }
    if (y == 1) {
        return Quot256Rem64.new(xDw0, xDw1, xDw2, xDw3, 0);
    }

    const yw: u128 = y;
    const q3 = u64c(xDw3) / y;
    var r: u64 = u64c(xDw3) % y;

    var acc: u128 = (@as(u128, r) << 64) | u64c(xDw2);
    const q2: u64 = @truncate(acc / yw);
    r = @truncate(acc % yw);

    acc = (@as(u128, r) << 64) | u64c(xDw1);
    const q1: u64 = @truncate(acc / yw);
    r = @truncate(acc % yw);

    acc = (@as(u128, r) << 64) | u64c(xDw0);
    const q0: u64 = @truncate(acc / yw);
    r = @truncate(acc % yw);

    return Quot256Rem64.new(@bitCast(q0), @bitCast(q1), @bitCast(q2), @bitCast(q3), @bitCast(r));
}

/// Typed U256 wrapper (§3.4); internal sugar for the U256 decimal-text helpers.
pub fn divRem256by64_typed(x: U256, y: u64) Quot256Rem64 {
    return divRem_q256r64_256x64(x.dw0(), x.dw1(), x.dw2(), x.dw3(), @bitCast(y));
}
