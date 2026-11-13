//! The U128 magnitude type (PrimitiveLayer.md §4.2, D-Z2).
//!
//! Zig has a native `u128`, permitted *inside* primitive bodies (§4.6); the
//! newtype keeps it off the public type shape so Core only ever sees the signed
//! `dw0`/`dw1` dword surface. Mirrors Rust D-R2 — a zero-cost wrapper confining
//! the native type exactly as §4.6 prescribes. `dw0` is least significant (D23).

const std = @import("std");
const impossible = @import("../verify.zig").impossible;

pub const U128 = struct {
    v: u128,

    /// Low dword (bits 0..64), reinterpreted as signed (Swift `dw0`).
    pub inline fn dw0(self: U128) i64 {
        return @bitCast(@as(u64, @truncate(self.v)));
    }

    /// High dword (bits 64..128), reinterpreted as signed (Swift `dw1`).
    pub inline fn dw1(self: U128) i64 {
        return @bitCast(@as(u64, @truncate(self.v >> 64)));
    }

    /// Parse a decimal magnitude; aborts on malformed input (debug carve-out).
    pub fn from(str: []const u8) U128 {
        const c = std.fmt.parseInt(u128, str, 10) catch impossible("cannot parse a U128");
        return U128{ .v = c };
    }
};

test "dw accessors split native u128" {
    const x = U128{ .v = (@as(u128, 0xDEAD_BEEF_CAFE_1234) << 64) | 0x0011_2233_4455_6677 };
    try std.testing.expectEqual(@as(i64, 0x0011_2233_4455_6677), x.dw0());
    try std.testing.expectEqual(@as(i64, @bitCast(@as(u64, 0xDEAD_BEEF_CAFE_1234))), x.dw1());
}

test "from decimal string" {
    const x = U128.from("340282366920938463463374607431768211455"); // 2^128 - 1
    try std.testing.expectEqual(@as(i64, -1), x.dw0());
    try std.testing.expectEqual(@as(i64, -1), x.dw1());
}
