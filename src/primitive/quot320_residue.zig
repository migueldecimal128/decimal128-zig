//! Result aggregate for the 320-bit divPow10 family (D48ZigWorkOrder.md Z-1,
//! Swift Quot320.swift): a 320-bit quotient with the `Residue` of the discarded
//! digits. Stored as dword limbs (PrimitiveLayer.md D23), the uniform field
//! surface; `new` and `quot()` are the Zig-local spellings. Returned by value.

const Residue = @import("residue.zig").Residue;
const U320 = @import("u320.zig").U320;

pub const Quot320Residue = struct {
    quotDw0: i64,
    quotDw1: i64,
    quotDw2: i64,
    quotDw3: i64,
    quotDw4: i64,
    residue: Residue,

    pub inline fn new(quotient: U320, residue: Residue) Quot320Residue {
        return Quot320Residue{
            .quotDw0 = quotient.dw0(),
            .quotDw1 = quotient.dw1(),
            .quotDw2 = quotient.dw2(),
            .quotDw3 = quotient.dw3(),
            .quotDw4 = quotient.dw4(),
            .residue = residue,
        };
    }

    pub inline fn quot(self: Quot320Residue) U320 {
        return U320.new(self.quotDw0, self.quotDw1, self.quotDw2, self.quotDw3, self.quotDw4);
    }
};
