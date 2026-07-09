//! Division result aggregate (PrimitiveLayer.md D23): 128-bit quotient magnitude
//! paired with a 64-bit remainder, stored as dword limbs (role-major,
//! ascending). Returned by value (§5).

const U128 = @import("u128.zig").U128;

pub const Quot128Rem64 = struct {
    quotDw0: i64,
    quotDw1: i64,
    remDw0: i64,

    pub inline fn new(quotDw0: i64, quotDw1: i64, remDw0: i64) Quot128Rem64 {
        return Quot128Rem64{ .quotDw0 = quotDw0, .quotDw1 = quotDw1, .remDw0 = remDw0 };
    }

    pub inline fn from_quot_rem(quotient: U128, remainder: i64) Quot128Rem64 {
        return Quot128Rem64{ .quotDw0 = quotient.dw0(), .quotDw1 = quotient.dw1(), .remDw0 = remainder };
    }
};
