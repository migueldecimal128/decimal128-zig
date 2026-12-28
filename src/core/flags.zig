// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Accumulating set of IEEE 754 exception flags: a packed i64 bit word, bit positions
//! per Exception754. Contexts derived from a common parent share a single flag sink, so
//! mutations through any of them are visible through all, which is the intended
//! behavior for chained calculations under varying rounding modes. Flags performs no
//! internal synchronization: a Context (and therefore its Flags) is for use within a
//! single task, so with concurrency, construct one context per task.
//!
//! In Zig: Flags is carried by value, and the Context refers to a caller-owned Flags by
//! pointer (CrossPlatformArchitecture.md Section 4.7).

const std = @import("std");
const Exception754 = @import("exception754.zig").Exception754;

pub const Flags = struct {
    bits: i64 = 0,

    pub inline fn new() Flags {
        return Flags{ .bits = 0 };
    }

    pub inline fn set(self: *Flags, exception: Exception754) void {
        self.bits |= exception.mask();
    }

    pub inline fn clear(self: *Flags, exception: Exception754) void {
        self.bits &= ~exception.mask();
    }

    pub inline fn clearAll(self: *Flags) void {
        self.bits = 0;
    }

    pub inline fn isSet(self: Flags, exception: Exception754) bool {
        return (self.bits & exception.mask()) != 0;
    }

    /// Raw flag word. Provided for fast "any flags set?" checks
    /// (`flags.raw() == 0`) and for serialization in test harnesses.
    pub inline fn raw(self: Flags) i64 {
        return self.bits;
    }

    /// Canonical letter rendering of the signaled exceptions.
    ///
    /// This is *the* standard flag representation across all three test
    /// suites (fptest, Intel, dectest) -- fptest's letter string, promoted to
    /// the lingua franca. Maps each flag to its single letter:
    ///
    ///   `x` = inexact, `u` = underflow, `o` = overflow,
    ///   `z` = divisionByZero, `i` = invalidOperation
    ///
    /// Returned in `xuozi` order regardless of which combination is set.
    pub fn exceptionLetters(self: Flags, out: []u8) usize {
        var n: usize = 0;
        if (self.isSet(.INEXACT)) {
            out[n] = 'x';
            n += 1;
        }
        if (self.isSet(.UNDERFLOW)) {
            out[n] = 'u';
            n += 1;
        }
        if (self.isSet(.OVERFLOW)) {
            out[n] = 'o';
            n += 1;
        }
        if (self.isSet(.DIVISION_BY_ZERO)) {
            out[n] = 'z';
            n += 1;
        }
        if (self.isSet(.INVALID_OPERATION)) {
            out[n] = 'i';
            n += 1;
        }
        return n;
    }
};
