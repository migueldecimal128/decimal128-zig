//! Result aggregate for the 256-bit divPow10 family (PrimitiveLayer.md D17): a
//! 256-bit quotient magnitude paired with the `Residue` categorizing the digits
//! shifted out to the right. Returned by value (§5). Constructed in Core
//! (DivBarrett, DivRangeRecipMulPow10, DivPow10, U256Div).

const Residue = @import("residue.zig").Residue;

pub const Quot256Residue = struct {
    quotDw0: i64,
    quotDw1: i64,
    quotDw2: i64,
    quotDw3: i64,
    residue: Residue,

    pub inline fn new(quotDw0: i64, quotDw1: i64, quotDw2: i64, quotDw3: i64, residue: Residue) Quot256Residue {
        return Quot256Residue{
            .quotDw0 = quotDw0,
            .quotDw1 = quotDw1,
            .quotDw2 = quotDw2,
            .quotDw3 = quotDw3,
            .residue = residue,
        };
    }
};
