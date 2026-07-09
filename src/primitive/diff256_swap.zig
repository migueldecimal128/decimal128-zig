//! Result aggregate for the 256-bit subAbs family (PrimitiveLayer.md D2):
//! |x − y| paired with whether the operands were swapped (y > x). Returned by
//! value (§5.1).

const U256 = @import("u256.zig").U256;

pub const Diff256Swap = struct {
    diffDw0: i64,
    diffDw1: i64,
    diffDw2: i64,
    diffDw3: i64,
    swap: bool,

    pub inline fn new(diffDw0: i64, diffDw1: i64, diffDw2: i64, diffDw3: i64, swap: bool) Diff256Swap {
        return Diff256Swap{
            .diffDw0 = diffDw0,
            .diffDw1 = diffDw1,
            .diffDw2 = diffDw2,
            .diffDw3 = diffDw3,
            .swap = swap,
        };
    }

    pub inline fn from_diff(value: U256, swap: bool) Diff256Swap {
        return Diff256Swap{
            .diffDw0 = value.dw0(),
            .diffDw1 = value.dw1(),
            .diffDw2 = value.dw2(),
            .diffDw3 = value.dw3(),
            .swap = swap,
        };
    }

    pub inline fn diff256(self: Diff256Swap) U256 {
        return U256.new(self.diffDw0, self.diffDw1, self.diffDw2, self.diffDw3);
    }
};
