//! The five IEEE 754-2019 exceptions a decimal operation may signal. Each
//! discriminant is a fixed bit position in the `Flags` word; do not reorder
//! (CrossPlatformArchitecture.md §6.4). Core-internal (not wrapper-facing).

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

test "exception masks" {
    const std = @import("std");
    try std.testing.expectEqual(@as(i64, 1), Exception754.INVALID_OPERATION.mask());
    try std.testing.expectEqual(@as(i64, 16), Exception754.INEXACT.mask());
}
