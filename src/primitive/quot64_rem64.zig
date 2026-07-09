//! Division result aggregate (PrimitiveLayer.md D23): 64-bit quotient paired
//! with 64-bit remainder, dword limbs (role-major, ascending). Returned by
//! value (§5).

pub const Quot64Rem64 = struct {
    quotDw0: i64,
    remDw0: i64,

    pub inline fn new(quotDw0: i64, remDw0: i64) Quot64Rem64 {
        return Quot64Rem64{ .quotDw0 = quotDw0, .remDw0 = remDw0 };
    }
};
