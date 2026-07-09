//! Idiomatic public value enums for the wrapper — the camelCase faces of the
//! core's load-bearing integer codes (CrossPlatformArchitecture.md §6.4). The
//! numeric values mirror the core ordering exactly, so a snapshot crosses the
//! wrapper/core boundary as a single integer with no translation.

const std = @import("std");
const c754 = @import("../core/comparison754.zig");
const dmod = @import("../core/d128.zig");

// MARK: - DecimalStyle

/// A textual-rendering style for `Decimal128.string(_)`. Mirrors the core's
/// `FORMAT_*` codes.
pub const DecimalStyle = enum(i64) {
    /// GDAS "to-scientific-string": plain decimal when the adjusted exponent
    /// allows, scientific otherwise. What `description` uses.
    automatic = 0,
    /// Always exponential notation.
    exponential = 1,
    /// GDAS "to-engineering-string": exponent constrained to a multiple of 3.
    engineering = 2,
    /// Raw cohort form, `coefficient × 10^qExp` — preserves exact internal state.
    coefficientExponent = 3,

    pub inline fn code(self: DecimalStyle) i64 {
        return @intFromEnum(self);
    }
};

// MARK: - DecimalComparison

/// The outcome of an IEEE 754 comparison of two `Decimal128` values.
/// `unordered` arises only from the quiet/signaling numeric comparisons when an
/// operand is NaN; the total-order comparisons never produce it.
pub const DecimalComparison = enum {
    /// The receiver is less than the operand.
    ascending,
    /// The two compare equal (numerically, or — for total order — identically).
    equal,
    /// The receiver is greater than the operand.
    descending,
    /// At least one operand is NaN, so the two are not numerically ordered.
    unordered,

    /// Map a `CMP754_*` code to the public enum.
    pub fn fromCode(cmp: i64) DecimalComparison {
        return switch (cmp) {
            c754.CMP754_LT => .ascending,
            c754.CMP754_EQ => .equal,
            c754.CMP754_GT => .descending,
            else => .unordered,
        };
    }
};

// MARK: - DecimalFlags

/// The set of IEEE 754-2019 exceptions raised by an operation. A value-type
/// snapshot read from a `DecimalContext`. The bit positions are identical to the
/// core's `Exception754` ordering, so a snapshot crosses the boundary as one
/// integer with no translation.
pub const DecimalFlags = struct {
    rawValue: i64 = 0,

    pub const none = DecimalFlags{ .rawValue = 0 };
    /// `0/0`, `∞ − ∞`, a signaling NaN operand, …
    pub const invalidOperation = DecimalFlags{ .rawValue = 1 << 0 };
    /// A finite nonzero value divided by zero.
    pub const divisionByZero = DecimalFlags{ .rawValue = 1 << 1 };
    /// The result's magnitude exceeded the largest representable finite value.
    pub const overflow = DecimalFlags{ .rawValue = 1 << 2 };
    /// The result was tiny and lost precision to subnormal representation.
    pub const underflow = DecimalFlags{ .rawValue = 1 << 3 };
    /// The result had to be rounded; it is not exactly the true value.
    pub const inexact = DecimalFlags{ .rawValue = 1 << 4 };

    pub inline fn contains(self: DecimalFlags, other: DecimalFlags) bool {
        return (self.rawValue & other.rawValue) == other.rawValue;
    }
    pub inline fn unionWith(self: DecimalFlags, other: DecimalFlags) DecimalFlags {
        return .{ .rawValue = self.rawValue | other.rawValue };
    }
    pub inline fn subtracting(self: DecimalFlags, other: DecimalFlags) DecimalFlags {
        return .{ .rawValue = self.rawValue & ~other.rawValue };
    }
    pub inline fn eql(self: DecimalFlags, other: DecimalFlags) bool {
        return self.rawValue == other.rawValue;
    }
    pub inline fn isEmpty(self: DecimalFlags) bool {
        return self.rawValue == 0;
    }
};

// MARK: - FloatingPointClass

/// The IEEE 754 class of a value (the `Double.floatingPointClass` analog).
/// Mirrors the core's `CLASS_*` codes.
pub const FloatingPointClass = enum(i64) {
    signalingNaN = dmod.CLASS_SIGNALING_NAN,
    quietNaN = dmod.CLASS_QUIET_NAN,
    negativeInfinity = dmod.CLASS_NEGATIVE_INFINITY,
    negativeNormal = dmod.CLASS_NEGATIVE_NORMAL,
    negativeSubnormal = dmod.CLASS_NEGATIVE_SUBNORMAL,
    negativeZero = dmod.CLASS_NEGATIVE_ZERO,
    positiveZero = dmod.CLASS_POSITIVE_ZERO,
    positiveSubnormal = dmod.CLASS_POSITIVE_SUBNORMAL,
    positiveNormal = dmod.CLASS_POSITIVE_NORMAL,
    positiveInfinity = dmod.CLASS_POSITIVE_INFINITY,

    pub inline fn code(self: FloatingPointClass) i64 {
        return @intFromEnum(self);
    }
};

test "flag set algebra" {
    const f = DecimalFlags.inexact.unionWith(DecimalFlags.overflow);
    try std.testing.expect(f.contains(DecimalFlags.inexact));
    try std.testing.expect(f.contains(DecimalFlags.overflow));
    try std.testing.expect(!f.contains(DecimalFlags.underflow));
    try std.testing.expect(f.subtracting(DecimalFlags.overflow).eql(DecimalFlags.inexact));
}

test "comparison from code" {
    try std.testing.expect(DecimalComparison.fromCode(c754.CMP754_LT) == .ascending);
    try std.testing.expect(DecimalComparison.fromCode(c754.CMP754_EQ) == .equal);
    try std.testing.expect(DecimalComparison.fromCode(c754.CMP754_GT) == .descending);
    try std.testing.expect(DecimalComparison.fromCode(c754.CMP754_UNORDERED) == .unordered);
}
