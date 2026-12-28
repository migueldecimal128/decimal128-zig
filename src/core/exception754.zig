// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The five IEEE 754-2019 exceptions that may be signaled by decimal floating-point
//! operations. Each one's value is a fixed bit position in the Flags word. The values
//! are part of the on-the-wire flag encoding (CrossPlatformArchitecture.md Section 6.4);
//! do not reorder.
//!
//! In Zig: core-internal (not wrapper-facing).

pub const Exception754 = enum(i64) {
    INVALID_OPERATION = 0,
    DIVISION_BY_ZERO = 1,
    OVERFLOW = 2,
    UNDERFLOW = 3,
    INEXACT = 4,

    /// The bit mask for this exception within an i64 flag word.
    pub inline fn mask(self: Exception754) i64 {
        return @as(i64, 1) << @intCast(@intFromEnum(self));
    }
};
