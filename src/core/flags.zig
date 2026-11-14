//! Accumulating set of IEEE 754 exception flags (a packed i64 bit word, bit
//! positions per Exception754). In the Swift reference this is a shared reference
//! type so derived contexts accumulate into one sink; the Zig value-return arm
//! carries it by value and the Context refers to a caller-owned Flags by pointer
//! (settled with Context, §4.7). Performs no synchronization.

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

    pub inline fn eq(self: Flags, other: Flags) bool {
        return self.bits == other.bits;
    }

    /// Canonical `xuozi`-ordered letter rendering of the signaled exceptions —
    /// the lingua franca across the fptest/Intel/dectest suites. Writes into
    /// `out` (>= 5 bytes) and returns the letter count (§4.7.2 caller-buffer form).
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

test "flags set / clear / query" {
    var f = Flags.new();
    try std.testing.expect(!f.isSet(.INEXACT));
    f.set(.INEXACT);
    f.set(.UNDERFLOW);
    try std.testing.expect(f.isSet(.INEXACT));
    try std.testing.expectEqual(@as(i64, 0b11000), f.raw());
    f.clear(.INEXACT);
    try std.testing.expect(!f.isSet(.INEXACT));
    f.clearAll();
    try std.testing.expectEqual(@as(i64, 0), f.raw());
}

test "exception letters in xuozi order" {
    var f = Flags.new();
    f.set(.INVALID_OPERATION);
    f.set(.INEXACT);
    f.set(.OVERFLOW);
    var buf: [8]u8 = undefined;
    const n = f.exceptionLetters(&buf);
    try std.testing.expectEqualStrings("xoi", buf[0..n]);
}
