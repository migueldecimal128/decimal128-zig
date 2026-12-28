// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Result aggregate for trailing-zero-digit stripping (D18): the stripped
//! 128-bit magnitude paired with the number of zero digits removed.
//!
//! Stored as dword limbs (PrimitiveLayer.md D23): the field list -- names,
//! types, declaration order (role-major, ascending; non-limb scalars
//! last) -- is the uniform cross-platform surface; constructors and typed
//! accessors are platform-local spellings.
//!
//! Cross-platform shape (CrossPlatformArchitecture.md Section 5): Swift and C
//! return this struct by value; Java and Kotlin value-return under
//! verified escape analysis, with measured fallback to fill-in.

pub const Stripped128StripCount = struct {
    strippedDw0: i64,
    strippedDw1: i64,
    stripCount: i64,

    pub inline fn new(strippedDw0: i64, strippedDw1: i64, stripCount: i64) Stripped128StripCount {
        return Stripped128StripCount{ .strippedDw0 = strippedDw0, .strippedDw1 = strippedDw1, .stripCount = stripCount };
    }
};
