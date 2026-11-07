//! Compile-time D38 constants for ln / log10 (Padé weights + per-digit ln/log10
//! tables), transliterated byte-for-byte from the generated C literals.

const D38 = @import("d38.zig").D38;

pub const PADE_LN_P_COUNT: i64 = 9;
pub const PADE_LOG_Q_COUNT: i64 = 10;

inline fn w(lo: u64, hi: u64, qeb: i32) D38 {
    return D38{ .coeffLo64 = @bitCast(lo), .coeffHi64 = @bitCast(hi), .qExpAndSignBit = qeb };
}

pub const D38_ONE: D38 = w(0x1, 0x0, 0); // 1
pub const D38_Z_THRESHOLD: D38 = w(0x2, 0x0, -4); // 0.02
pub const D38_LN10: D38 = w(0x00f92d091faa68dc, 0x11529e19baaed959, -74); // 2.302585092994...

pub const padeLnPWeights = [9]D38{
    w(0x0000000000000001, 0x0000000000000000, 0),
    w(0x0000000000000004, 0x0000000000000000, 0),
    w(0xbc36842028282828, 0x314e64d038518c90, -74),
    w(0x27488fa078787878, 0x2a982984f704c5d4, -74),
    w(0x1a5a896387878788, 0x14c9cc2f45e3cf10, -74),
    w(0x5788ac7ebebebebf, 0x38f0a5705c9c3656, -76),
    w(0xebef05ad2fd2fd30, 0x0824a912390f6e71, -76),
    w(0x7d4672b3db9813dc, 0x32f0cc901cdcd34f, -80),
    w(0x5fa4c0d2d5a88fed, 0x08c137256360cf1e, -82),
};
pub const padeLog10PWeights = [9]D38{
    w(0x28178c5edd064c45, 0x20ac351d00b129f6, -76),
    w(0x10096b592535b81c, 0x0d11aed866ad43fc, -74),
    w(0xa591f174e2edaa35, 0x1569d60291a54dd2, -74),
    w(0xb894dca6a68cfa3e, 0x127f9e124d917b85, -74),
    w(0x95fefa404fd2918a, 0x09073a324ab1dbab, -74),
    w(0xc3fdbe9216b877f8, 0x18ba8e9976fc8d2f, -76),
    w(0x0132cecbf4de069b, 0x235d90b315d91582, -78),
    w(0x29dff48f5573e1bb, 0x161f8c0d446616b4, -80),
    w(0x731975963a3039ef, 0x2605799130309d63, -84),
};
pub const padeLogQWeights = [10]D38{
    w(0x0000000000000001, 0x0000000000000000, 0),
    w(0x000000000000002d, 0x0000000000000000, -2),
    w(0x535fecd2d2d2d2d3, 0x3fb9c2707cde945b, -74),
    w(0x8fc741c1e1e1e1e2, 0x410da1282a233772, -74),
    w(0x56445aa787878788, 0x27082d7e7faebade, -74),
    w(0xfa3cfbce1e1e1e1e, 0x0df0a2889b50b073, -74),
    w(0x63c54cba7f6bba7f, 0x1c9846d693edb8b9, -76),
    w(0x0f77f6c7d1aa47d2, 0x1ea327539e7eb3a2, -78),
    w(0xefc22a5ad3aa7dbc, 0x0ded11e030c53a60, -80),
    w(0xedf42f0f95d9e10a, 0x0f79304e6f1407f9, -84),
};
pub const D38_LN_TABLE = [10]D38{
    w(0x0000000000000000, 0x0000000000000000, 0),
    w(0x0000000000000000, 0x0000000000000000, 0),
    w(0x43d4c3f714899de8, 0x34258773b151f6b7, -76),
    w(0xf965bf005dca9056, 0x0843d9ad862bb4d5, -74),
    w(0x40c427316a81ec62, 0x0a6de7e3f04397be, -74),
    w(0xe09719706a6972ab, 0x0c1baa27c28d0d79, -74),
    w(0x19c7d299130b8687, 0x0d7acd9f7e4d80b5, -74),
    w(0x8a84e0f01e179830, 0x0ea3afc6aa7f4643, -74),
    w(0x61263aca1fc2e292, 0x0fa4dbd5e865639d, -74),
    w(0xf2cb7e00bb9520ad, 0x1087b35b0c5769ab, -74),
};
pub const D38_LOG10_TABLE = [10]D38{
    w(0x0000000000000000, 0x0000000000000000, 0),
    w(0x0000000000000000, 0x0000000000000000, 0),
    w(0x68f5642dab7d5095, 0x16a5a077ce18b916, -76),
    w(0xbd07496ab84229a8, 0x23e50567d65bf3bf, -76),
    w(0xd1eac85b56faa12a, 0x2d4b40ef9c31722c, -76),
    w(0xa094be125482af6b, 0x3495ac308c6e0b63, -76),
    w(0x25fcad9863bf7a3d, 0x3a8aa5dfa474acd6, -76),
    w(0x1c18c8d8090ee114, 0x3f93ff07c0fb9b16, -76),
    w(0x3ae02c890277f1be, 0x43f0e1676a4a2b43, -76),
    w(0x7a0e92d570845350, 0x47ca0acfacb7e77f, -76),
};
