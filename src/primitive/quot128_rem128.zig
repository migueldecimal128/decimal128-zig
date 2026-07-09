//! Division result aggregate (PrimitiveLayer.md D23): 128-bit quotient magnitude
//! paired with a 128-bit remainder, stored as dword limbs (role-major,
//! ascending). Returned by value (§5).

const U128 = @import("u128.zig").U128;

pub const Quot128Rem128 = struct {
    quotDw0: i64,
    quotDw1: i64,
    remDw0: i64,
    remDw1: i64,

    pub inline fn new(quotDw0: i64, quotDw1: i64, remDw0: i64, remDw1: i64) Quot128Rem128 {
        return Quot128Rem128{ .quotDw0 = quotDw0, .quotDw1 = quotDw1, .remDw0 = remDw0, .remDw1 = remDw1 };
    }

    pub inline fn from_quot_rem(quotient: U128, remainder: U128) Quot128Rem128 {
        return Quot128Rem128{
            .quotDw0 = quotient.dw0(),
            .quotDw1 = quotient.dw1(),
            .remDw0 = remainder.dw0(),
            .remDw1 = remainder.dw1(),
        };
    }
};
