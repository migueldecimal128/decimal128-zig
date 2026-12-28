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
//! return this struct by value; Java and Kotlin value-return an immutable
//! instance.

pub const Quot256Rem128 = struct {
    quotDw0: i64,
    quotDw1: i64,
    quotDw2: i64,
    quotDw3: i64,
    remDw0: i64,
    remDw1: i64,

    pub inline fn new(
        quotDw0: i64,
        quotDw1: i64,
        quotDw2: i64,
        quotDw3: i64,
        remDw0: i64,
        remDw1: i64,
    ) Quot256Rem128 {
        return Quot256Rem128{
            .quotDw0 = quotDw0,
            .quotDw1 = quotDw1,
            .quotDw2 = quotDw2,
            .quotDw3 = quotDw3,
            .remDw0 = remDw0,
            .remDw1 = remDw1,
        };
    }
};
