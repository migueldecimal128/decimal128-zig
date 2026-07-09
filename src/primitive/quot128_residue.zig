//! Result aggregate for the divPow10 q128res family (PrimitiveLayer.md D17): a
//! 128-bit quotient magnitude paired with the `Residue` categorizing the digits
//! shifted out to the right. The non-limb `residue` scalar trails. Returned by
//! value (§5).

const U128 = @import("u128.zig").U128;
const Residue = @import("residue.zig").Residue;

pub const Quot128Residue = struct {
    quotDw0: i64,
    quotDw1: i64,
    residue: Residue,

    pub inline fn new(quotDw0: i64, quotDw1: i64, residue: Residue) Quot128Residue {
        return Quot128Residue{ .quotDw0 = quotDw0, .quotDw1 = quotDw1, .residue = residue };
    }

    pub inline fn from_quot(quotient: U128, residue: Residue) Quot128Residue {
        return Quot128Residue{ .quotDw0 = quotient.dw0(), .quotDw1 = quotient.dw1(), .residue = residue };
    }
};
