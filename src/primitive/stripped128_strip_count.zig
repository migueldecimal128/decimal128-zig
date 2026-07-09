//! Result aggregate for trailing-zero-digit stripping (PrimitiveLayer.md D18):
//! the stripped 128-bit magnitude paired with the number of zero digits removed
//! (non-limb scalar last). Returned by value (§5).

pub const Stripped128StripCount = struct {
    strippedDw0: i64,
    strippedDw1: i64,
    stripCount: i64,

    pub inline fn new(strippedDw0: i64, strippedDw1: i64, stripCount: i64) Stripped128StripCount {
        return Stripped128StripCount{ .strippedDw0 = strippedDw0, .strippedDw1 = strippedDw1, .stripCount = stripCount };
    }
};
