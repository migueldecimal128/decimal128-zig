//! Division result aggregate (PrimitiveLayer.md D23): 64-bit quotient paired
//! with a 128-bit remainder, dword limbs (role-major, ascending). Produced by
//! the Möller–Granlund DIV3BY2 step; the a < d remainder can occupy the full
//! 128 bits of the two-limb divisor. Returned by value (§5).

pub const Quot64Rem128 = struct {
    quotDw0: i64,
    remDw0: i64,
    remDw1: i64,

    pub inline fn new(quotDw0: i64, remDw0: i64, remDw1: i64) Quot64Rem128 {
        return Quot64Rem128{ .quotDw0 = quotDw0, .remDw0 = remDw0, .remDw1 = remDw1 };
    }
};
