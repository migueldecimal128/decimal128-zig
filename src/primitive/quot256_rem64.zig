//! Result aggregate for the 256-bit division kernels (PrimitiveLayer.md D23): a
//! 256-bit quotient magnitude paired with a 64-bit remainder, dword limbs
//! (role-major, ascending). Returned by value (§5).

pub const Quot256Rem64 = struct {
    quotDw0: i64,
    quotDw1: i64,
    quotDw2: i64,
    quotDw3: i64,
    remDw0: i64,

    pub inline fn new(quotDw0: i64, quotDw1: i64, quotDw2: i64, quotDw3: i64, remDw0: i64) Quot256Rem64 {
        return Quot256Rem64{
            .quotDw0 = quotDw0,
            .quotDw1 = quotDw1,
            .quotDw2 = quotDw2,
            .quotDw3 = quotDw3,
            .remDw0 = remDw0,
        };
    }
};
