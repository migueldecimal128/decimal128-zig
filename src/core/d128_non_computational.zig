//! The IEEE 754 sign-manipulation operations that never signal: negate, abs,
//! copy, copySign. They operate purely on the dfd sign bit (dw1 bit 49).

const std = @import("std");
const d128 = @import("d128.zig");
const D128 = d128.D128;

const SIGN_BIT: i64 = @as(i64, 1) << 49;

pub inline fn d128_negate(x: D128) D128 {
    return D128.new(x.ubdLo64, x.ubdHi64 ^ SIGN_BIT);
}

/// The two-arg Swift `negate(_:_:)` overload; conditional negation.
pub inline fn d128_negateIf(x: D128, performNegation: bool) D128 {
    return D128.new(x.ubdLo64, x.ubdHi64 ^ (@as(i64, @intFromBool(performNegation)) << 49));
}

pub inline fn d128_abs(x: D128) D128 {
    return D128.new(x.ubdLo64, x.ubdHi64 & ~SIGN_BIT);
}

pub inline fn d128_copy(x: D128) D128 {
    return x;
}

pub inline fn d128_copySign(x: D128, signDonor: D128) D128 {
    // Transplant the donor's sign bit (dfd bit 113 = dw1 bit 49).
    return D128.new(x.ubdLo64, (x.ubdHi64 & ~SIGN_BIT) | (signDonor.ubdHi64 & SIGN_BIT));
}
