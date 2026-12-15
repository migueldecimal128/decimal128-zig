//! U192 and U320, the integer types written for the D48 domain, which is gone; nothing
//! in the library uses them now (u320_test.zig tests them). U192 holds a 48-digit
//! coefficient as a value (< 10^48 < 2^160, three limbs); U320 holds a value below
//! 10^96 (< 2^320, five limbs). Both mirror U256: signed i64 limb fields in ascending order
//! (D23), with the arithmetic on unsigned 64-bit limbs.
//!
//! In Zig: as U256 (D-Z2), a native integer behind a newtype exposing the signed dword
//! surface dw0()..dw4(). The arithmetic is native (D-Z9, Z-2); the divide kernels are
//! hand-written (u320_div_mg.zig, div_pow10_recipmul320.zig).

const std = @import("std");
const verify = @import("../verify.zig").verify;
const impossible = @import("../verify.zig").impossible;

inline fn u64c(dw: i64) u64 {
    return @bitCast(dw);
}
inline fn dwAt(v: anytype, comptime i: comptime_int) i64 {
    return @bitCast(@as(u64, @truncate(v >> (64 * i))));
}

pub const U192 = struct {
    v: u192,

    pub inline fn new(d0: i64, d1: i64, d2: i64) U192 {
        return U192{ .v = (@as(u192, u64c(d2)) << 128) | (@as(u192, u64c(d1)) << 64) | @as(u192, u64c(d0)) };
    }
    pub inline fn fromDw0(d0: i64) U192 {
        return U192{ .v = u64c(d0) };
    }
    pub inline fn zero() U192 {
        return U192{ .v = 0 };
    }
    pub inline fn isZero(self: U192) bool {
        return self.v == 0;
    }
    pub inline fn dw0(self: U192) i64 {
        return dwAt(self.v, 0);
    }
    pub inline fn dw1(self: U192) i64 {
        return dwAt(self.v, 1);
    }
    pub inline fn dw2(self: U192) i64 {
        return dwAt(self.v, 2);
    }
};

pub const U320 = struct {
    v: u320,

    pub inline fn new(d0: i64, d1: i64, d2: i64, d3: i64, d4: i64) U320 {
        return U320{ .v = (@as(u320, u64c(d4)) << 256) | (@as(u320, u64c(d3)) << 192) |
            (@as(u320, u64c(d2)) << 128) | (@as(u320, u64c(d1)) << 64) | @as(u320, u64c(d0)) };
    }
    pub inline fn fromDw0(d0: i64) U320 {
        return U320{ .v = u64c(d0) };
    }
    /// Widen a U192 (zero-extended).
    pub inline fn fromU192(x: U192) U320 {
        return U320{ .v = x.v };
    }
    /// Narrow to a U192; the value must fit (dw3 == dw4 == 0).
    pub inline fn toU192(self: U320) U192 {
        verify((self.v >> 192) == 0, "U320 does not fit 192 bits");
        return U192{ .v = @truncate(self.v) };
    }
    pub inline fn zero() U320 {
        return U320{ .v = 0 };
    }
    pub inline fn isZero(self: U320) bool {
        return self.v == 0;
    }
    pub inline fn dw0(self: U320) i64 {
        return dwAt(self.v, 0);
    }
    pub inline fn dw1(self: U320) i64 {
        return dwAt(self.v, 1);
    }
    pub inline fn dw2(self: U320) i64 {
        return dwAt(self.v, 2);
    }
    pub inline fn dw3(self: U320) i64 {
        return dwAt(self.v, 3);
    }
    pub inline fn dw4(self: U320) i64 {
        return dwAt(self.v, 4);
    }
};

// MARK: - Compare, bit length

/// -1, 0 or 1 as x <, ==, > y (unsigned).
pub inline fn cmp_int_320x320(x: U320, y: U320) i64 {
    return if (x.v < y.v) -1 else if (x.v == y.v) 0 else 1;
}

pub inline fn isLt_bool_320x320(x: U320, y: U320) bool {
    return x.v < y.v;
}

/// Number of significant bits; 0 for x == 0.
pub inline fn bitLen_int_320(x: U320) i64 {
    return 320 - @as(i64, @clz(x.v));
}

/// Limb length: 0 for x == 0, else 1 + the index of the top nonzero limb.
pub inline fn limbLen_320(x: U320) i64 {
    return (bitLen_int_320(x) + 63) >> 6;
}

// MARK: - Shifts

/// x << n, 0 <= n < 320; bits shifted past 2^320 must be zero.
pub inline fn shl_320_320(x: U320, n: i64) U320 {
    verify((n >= 0) and (n < 320), "");
    verify((n == 0) or (bitLen_int_320(x) + n <= 320), "shl_320_320 overflow");
    return U320{ .v = x.v << @intCast(n) };
}

/// x >> n, 0 <= n < 320.
pub inline fn shr_320_320(x: U320, n: i64) U320 {
    verify((n >= 0) and (n < 320), "");
    return U320{ .v = x.v >> @intCast(n) };
}

/// True iff any of the low n bits (0 <= n <= 320) of x are set.
pub inline fn lowBitsNonZero_320(x: U320, n: i64) bool {
    verify((n >= 0) and (n <= 320), "");
    if (n <= 0) {
        return false;
    }
    if (n >= 320) {
        return x.v != 0;
    }
    return (x.v << @intCast(320 - n)) != 0; // shift amount 1..319
}

// MARK: - Add / sub

/// x + y, trapping on 320-bit overflow.
pub inline fn add_320_320x320(x: U320, y: U320) U320 {
    const r = @addWithOverflow(x.v, y.v);
    if (r[1] != 0) {
        impossible("add_320_320x320 overflow");
    }
    return U320{ .v = r[0] };
}

/// x + y for a one-limb y, trapping on 320-bit overflow.
pub inline fn add_320_320x64(x: U320, y: i64) U320 {
    return add_320_320x320(x, U320.fromDw0(y));
}

/// x - y, trapping on underflow (x < y).
pub inline fn sub_320_320x320(x: U320, y: U320) U320 {
    const r = @subWithOverflow(x.v, y.v);
    if (r[1] != 0) {
        impossible("sub_320_320x320 underflow");
    }
    return U320{ .v = r[0] };
}
