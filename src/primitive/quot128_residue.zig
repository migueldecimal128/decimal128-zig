// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Result aggregate for the `div_*_pow10_q128res_*` family: a 128-bit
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

const U128 = @import("u128.zig").U128;
const Residue = @import("residue.zig").Residue;

pub const Quot128Residue = struct {
    quotDw0: i64,
    quotDw1: i64,
    residue: Residue,

    pub inline fn new(quotDw0: i64, quotDw1: i64, residue: Residue) Quot128Residue {
        return Quot128Residue{ .quotDw0 = quotDw0, .quotDw1 = quotDw1, .residue = residue };
    }

    pub inline fn from_quot(quotient: U128, residue: Residue) Quot128Residue {
        return Quot128Residue{ .quotDw0 = quotient.dw0(), .quotDw1 = quotient.dw1(), .residue = residue };
    }
};
