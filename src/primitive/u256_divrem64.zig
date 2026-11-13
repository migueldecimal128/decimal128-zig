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

test "256 by 64 exact and remainder" {
    // (2^192 + 5) / 2^32-ish; use a concrete check via native u256.
    const x = @import("u256.zig").U256.new(7, 11, 13, 17);
    const qr = divRem_q256r64_256x64(x.dw0(), x.dw1(), x.dw2(), x.dw3(), 1000003);
    const q = @import("u256.zig").U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3).v;
    const rem: u256 = @as(u64, @bitCast(qr.remDw0));
    try std.testing.expectEqual(x.v / 1000003, q);
    try std.testing.expectEqual(x.v % 1000003, rem);
}

test "divide by one is identity" {
    const qr = divRem_q256r64_256x64(1, 2, 3, 4, 1);
    try std.testing.expectEqual(@as(i64, 4), qr.quotDw3);
    try std.testing.expectEqual(@as(i64, 0), qr.remDw0);
}
