//! Result aggregate for the 256-bit division kernels (PrimitiveLayer.md D23): a
//! 256-bit quotient magnitude paired with a 128-bit remainder, dword limbs
//! (role-major, ascending). Returned by value (§5). Constructed in Core (DivKnuth,
//! U256Div); no primitive returns it.

pub const Quot256Rem128 = struct {
    quotDw0: i64,
    quotDw1: i64,
    quotDw2: i64,
    quotDw3: i64,
    remDw0: i64,
    remDw1: i64,

    pub inline fn new(
        quotDw0: i64,
        quotDw1: i64,
        quotDw2: i64,
        quotDw3: i64,
        remDw0: i64,
        remDw1: i64,
    ) Quot256Rem128 {
        return Quot256Rem128{
            .quotDw0 = quotDw0,
            .quotDw1 = quotDw1,
            .quotDw2 = quotDw2,
            .quotDw3 = quotDw3,
            .remDw0 = remDw0,
            .remDw1 = remDw1,
        };
    }
};
