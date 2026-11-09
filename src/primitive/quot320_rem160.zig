//! Result aggregate for divRem_320_160_mg (D48ZigWorkOrder.md Z-1, Swift
//! Quot320.swift): a 320-bit quotient and a remainder below the (<= 160-bit)
//! divisor. Dword limbs as Quot320Residue.

const u320m = @import("u320.zig");
const U192 = u320m.U192;
const U320 = u320m.U320;

pub const Quot320Rem160 = struct {
    quotDw0: i64,
    quotDw1: i64,
    quotDw2: i64,
    quotDw3: i64,
    quotDw4: i64,
    remDw0: i64,
    remDw1: i64,
    remDw2: i64,

    pub inline fn new(quotient: U320, remainder: U192) Quot320Rem160 {
        return Quot320Rem160{
            .quotDw0 = quotient.dw0(),
            .quotDw1 = quotient.dw1(),
            .quotDw2 = quotient.dw2(),
            .quotDw3 = quotient.dw3(),
            .quotDw4 = quotient.dw4(),
            .remDw0 = remainder.dw0(),
            .remDw1 = remainder.dw1(),
            .remDw2 = remainder.dw2(),
        };
    }

    pub inline fn quot(self: Quot320Rem160) U320 {
        return U320.new(self.quotDw0, self.quotDw1, self.quotDw2, self.quotDw3, self.quotDw4);
    }

    pub inline fn rem(self: Quot320Rem160) U192 {
        return U192.new(self.remDw0, self.remDw1, self.remDw2);
    }
};
