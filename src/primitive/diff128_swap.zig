// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Result aggregate for the 128-bit subAbs form (PrimitiveLayer.md D2, D14):
//! the absolute difference |x - y| paired with a flag reporting whether the
//! operands were swapped (i.e. y > x).
//!
//! Stored as dword limbs (PrimitiveLayer.md D23): the field list -- names,
//! types, declaration order (role-major, ascending; non-limb scalars
//! last) -- is the uniform cross-platform surface; constructors and typed
//! accessors are platform-local spellings.
//!
//! Cross-platform shape (CrossPlatformArchitecture.md Section 5): Swift and C
//! return this struct by value; Java and Kotlin value-return under
//! verified escape analysis, with measured fallback to fill-in.

const U128 = @import("u128.zig").U128;
const fromLoHi_128_64x64 = @import("u128_arith.zig").fromLoHi_128_64x64;

pub const Diff128Swap = struct {
    diffDw0: i64,
    diffDw1: i64,
    swap: bool,

    pub inline fn new(diffDw0: i64, diffDw1: i64, swap: bool) Diff128Swap {
        return Diff128Swap{ .diffDw0 = diffDw0, .diffDw1 = diffDw1, .swap = swap };
    }

    pub inline fn from_diff(value: U128, swap: bool) Diff128Swap {
        return Diff128Swap{ .diffDw0 = value.dw0(), .diffDw1 = value.dw1(), .swap = swap };
    }

    pub inline fn diff128(self: Diff128Swap) U128 {
        return fromLoHi_128_64x64(self.diffDw0, self.diffDw1);
    }
};
