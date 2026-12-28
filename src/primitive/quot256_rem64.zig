// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Result aggregate for the 256-bit division kernels: a 256-bit quotient
//! magnitude paired with a 64-bit remainder.
//!
//! Stored as dword limbs (PrimitiveLayer.md D23): the field list -- names,
//! types, declaration order (role-major, ascending) -- is the uniform
//! cross-platform surface; constructors and typed accessors are
//! platform-local spellings.
//!
//! Cross-platform shape (CrossPlatformArchitecture.md Section 5): Swift and C
//! return this struct by value; Java and Kotlin value-return an immutable
//! instance.

pub const Quot256Rem64 = struct {
    quotDw0: i64,
    quotDw1: i64,
    quotDw2: i64,
    quotDw3: i64,
    remDw0: i64,

    pub inline fn new(quotDw0: i64, quotDw1: i64, quotDw2: i64, quotDw3: i64, remDw0: i64) Quot256Rem64 {
        return Quot256Rem64{
            .quotDw0 = quotDw0,
            .quotDw1 = quotDw1,
            .quotDw2 = quotDw2,
            .quotDw3 = quotDw3,
            .remDw0 = remDw0,
        };
    }
};
