// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Result aggregate for the `div_*_pow10_q256res_*` family: a 256-bit
//! quotient magnitude paired with the `Residue` categorizing the digits
//! shifted out to the right (the remainder).
//!
//! Stored as dword limbs (PrimitiveLayer.md D23): the field list -- names,
//! types, declaration order (role-major, ascending; non-limb scalars
//! last) -- is the uniform cross-platform surface; constructors and typed
//! accessors are platform-local spellings.
//!
//! Primitive-owned by the D11 shape rule since D17 made `Residue` a
//! 2-bit Int: every field is a regime scalar. Cross-platform shape
//! (CrossPlatformArchitecture.md Section 5): Swift and C return this struct by
//! value; Java and Kotlin value-return under verified escape analysis,
//! with measured fallback to fill-in.

const Residue = @import("residue.zig").Residue;

pub const Quot256Residue = struct {
    quotDw0: i64,
    quotDw1: i64,
    quotDw2: i64,
    quotDw3: i64,
    residue: Residue,

    pub inline fn new(quotDw0: i64, quotDw1: i64, quotDw2: i64, quotDw3: i64, residue: Residue) Quot256Residue {
        return Quot256Residue{
            .quotDw0 = quotDw0,
            .quotDw1 = quotDw1,
            .quotDw2 = quotDw2,
            .quotDw3 = quotDw3,
            .residue = residue,
        };
    }
};
