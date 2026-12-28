// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! U128 -- a pure 128-bit arithmetic magnitude (PrimitiveLayer.md Section 4.2). No
//! role-specific meaning: coefficient, quotient and intermediate are roles layered on by
//! usage, not subtypes. Core sees only the signed dword surface dw0/dw1, dw0 least
//! significant (D23); the arithmetic vocabulary over this type lives in U128Arith.
//!
//! In Zig: a newtype over the native u128 (D-Z2), which is permitted inside primitive
//! bodies (CrossPlatformArchitecture.md Section 4.6), as in Rust (D-R2).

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

    /// Parses a decimal magnitude into a U128; malformed input is impossible (a
    /// debug carve-out).
    pub fn from(str: []const u8) U128 {
        const c = std.fmt.parseInt(u128, str, 10) catch impossible("cannot parse a U128");
        return U128{ .v = c };
    }
};
