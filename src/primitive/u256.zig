//! The U256 magnitude type (PrimitiveLayer.md §4.2, D-Z2). Zig's unique
//! advantage: a native `u256`, confined behind a newtype exposing the signed
//! `dw0()`..`dw3()` dword surface (ascending, D23) for cross-port grep parity.
//! Cheap ops (shift/add/sub/widening-mul) go native (D-Z9); only the divide
//! kernels are hand-tuned. `dw0` is least significant.

const std = @import("std");
const verify = @import("../verify.zig").verify;

inline fn u64c(dw: i64) u64 {
    return @bitCast(dw);
}
inline fn lo64(v: u256) i64 {
    return @bitCast(@as(u64, @truncate(v)));
}

pub const U256 = struct {
    v: u256,

    /// Canonical ascending-limb constructor (params named d0..d3 to avoid
    /// shadowing the dw0()..dw3() accessor methods).
    pub inline fn new(d0: i64, d1: i64, d2: i64, d3: i64) U256 {
        return U256{ .v = (@as(u256, u64c(d3)) << 192) | (@as(u256, u64c(d2)) << 128) |
            (@as(u256, u64c(d1)) << 64) | @as(u256, u64c(d0)) };
    }

    pub inline fn dw0(self: U256) i64 {
        return lo64(self.v);
    }
    pub inline fn dw1(self: U256) i64 {
        return lo64(self.v >> 64);
    }
    pub inline fn dw2(self: U256) i64 {
        return lo64(self.v >> 128);
    }
    pub inline fn dw3(self: U256) i64 {
        return lo64(self.v >> 192);
    }

    // u128 half views (Swift-local §3.4; reconstructed from the native value).
    pub inline fn lo(self: U256) u128 {
        return @truncate(self.v);
    }
    pub inline fn hi(self: U256) u128 {
        return @truncate(self.v >> 128);
    }

    pub inline fn from_hi_lo(high: u128, low: u128) U256 {
        return U256{ .v = (@as(u256, high) << 128) | @as(u256, low) };
    }
    pub inline fn from_lo(low: u128) U256 {
        return U256{ .v = @as(u256, low) };
    }
    pub inline fn zero() U256 {
        return U256{ .v = 0 };
    }
    pub inline fn one() U256 {
        return U256{ .v = 1 };
    }

    /// Primitive-interior sugar (§3.4); core uses bitLen_int_256.
    pub inline fn bitLen(self: U256) i64 {
        return 256 - @as(i64, @clz(self.v));
    }
};

/// −1/0/+1 unsigned 256-bit compare (the cross-language uniform seam).
pub inline fn cmp_int_256x256(
    xDw0: i64,
    xDw1: i64,
    xDw2: i64,
    xDw3: i64,
    yDw0: i64,
    yDw1: i64,
    yDw2: i64,
    yDw3: i64,
) i64 {
    const x = U256.new(xDw0, xDw1, xDw2, xDw3).v;
    const y = U256.new(yDw0, yDw1, yDw2, yDw3).v;
    return if (x < y) -1 else if (x == y) 0 else 1;
}

// MARK: - The U256 shift family (native; §4.2)

/// Returns x shifted left by exactly 1 bit (bit 255 discarded).
pub inline fn shl1_256_256(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64) U256 {
    return U256{ .v = U256.new(xDw0, xDw1, xDw2, xDw3).v << 1 };
}

/// Returns x shifted right by exactly 1 bit (logical).
pub inline fn shr1_256_256(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64) U256 {
    return U256{ .v = U256.new(xDw0, xDw1, xDw2, xDw3).v >> 1 };
}

/// Returns x shifted right by n bits (logical); n in 0..256.
pub inline fn shr_256_256(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, n: i64) U256 {
    verify((n >= 0) and (n < 256), "");
    return U256{ .v = std.math.shr(u256, U256.new(xDw0, xDw1, xDw2, xDw3).v, n) };
}

/// Primitive-interior typed spelling (§3.4); internal — invisible to core.
pub inline fn shr_256_256_typed(x: U256, n: i64) U256 {
    return shr_256_256(x.dw0(), x.dw1(), x.dw2(), x.dw3(), n);
}

const expectEqual = std.testing.expectEqual;

test "dword surface round-trips" {
    const x = U256.new(1, 2, 3, 4);
    try expectEqual(@as(i64, 1), x.dw0());
    try expectEqual(@as(i64, 2), x.dw1());
    try expectEqual(@as(i64, 3), x.dw2());
    try expectEqual(@as(i64, 4), x.dw3());
    try expectEqual(@as(u256, (@as(u256, 4) << 192) | (@as(u256, 3) << 128) | (@as(u256, 2) << 64) | 1), x.v);
}

test "bitLen" {
    try expectEqual(@as(i64, 0), U256.zero().bitLen());
    try expectEqual(@as(i64, 1), U256.one().bitLen());
    try expectEqual(@as(i64, 256), U256.new(0, 0, 0, @bitCast(@as(u64, 0x8000_0000_0000_0000))).bitLen());
}

test "shifts cross limb boundaries" {
    const x = shl1_256_256(0, 0, 0, @bitCast(@as(u64, 0x8000_0000_0000_0000)));
    try expectEqual(@as(u256, 0), x.v); // top bit shifted out
    const y = shr_256_256(0, 0, 0, 1, 128); // 2^192 >> 128 == 2^64
    try expectEqual(U256.new(0, 1, 0, 0).v, y.v);
}

test "cmp orders by magnitude" {
    try expectEqual(@as(i64, -1), cmp_int_256x256(0, 0, 0, 1, 0, 0, 0, 2));
    try expectEqual(@as(i64, 1), cmp_int_256x256(5, 0, 0, 0, 4, 0, 0, 0));
    try expectEqual(@as(i64, 0), cmp_int_256x256(1, 2, 3, 4, 1, 2, 3, 4));
}
