// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Division result aggregate: quotient magnitude paired with remainder.
//!
//! Stored as dword limbs (PrimitiveLayer.md D23): the field list -- names,
//! types, declaration order (role-major, ascending) -- is the uniform
//! cross-platform surface; constructors and typed accessors are
//! platform-local spellings.
//!
//! Cross-platform shape (CrossPlatformArchitecture.md Section 5): Swift and C
//! return this struct by value; Java and Kotlin fill a caller-supplied mutable
//! instance (fill-in, PrimitiveLayer.md Section 6.4).

const U128 = @import("u128.zig").U128;

pub const Quot128Rem64 = struct {
    quotDw0: i64,
    quotDw1: i64,
    remDw0: i64,

    pub inline fn new(quotDw0: i64, quotDw1: i64, remDw0: i64) Quot128Rem64 {
        return Quot128Rem64{ .quotDw0 = quotDw0, .quotDw1 = quotDw1, .remDw0 = remDw0 };
    }

    pub inline fn from_quot_rem(quotient: U128, remainder: i64) Quot128Rem64 {
        return Quot128Rem64{ .quotDw0 = quotient.dw0(), .quotDw1 = quotient.dw1(), .remDw0 = remainder };
    }
};
