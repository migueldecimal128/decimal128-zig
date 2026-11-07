//! Compile-time D38 Padé weight tables for exp / exp10, transliterated
//! byte-for-byte from the generated C literals. The Q weights are P(−z) (odd
//! indices negated). Do not edit by hand — regenerate.

const D38 = @import("d38.zig").D38;
const U256 = @import("../primitive/u256.zig").U256;

pub const PADE_EXP_COUNT: i64 = 10;
pub const LN10_50_QEXP: i64 = -49;

inline fn w(lo: u64, hi: u64, qeb: i32) D38 {
    return D38{ .coeffLo64 = @bitCast(lo), .coeffHi64 = @bitCast(hi), .qExpAndSignBit = qeb };
}

pub const D38_EIGHT: D38 = w(0x8, 0x0, 0); // 8

// ln(10) to 50 digits: U256_LN10_50_COEFF × 10^-49.
pub const U256_LN10_50_COEFF: U256 = U256.new(
    @bitCast(@as(u64, 15733924570658476943)),
    @bitCast(@as(u64, 10197472284333201977)),
    67666894227,
    0,
);

pub const padeExpPWeights = [10]D38{
    w(0x0000000000000001, 0x0000000000000000, 0),
    w(0x0000000000000005, 0x0000000000000000, -2),
    w(0x3d5b8b8f0f0f0f0f, 0x08d9ccc8831ee9f0, -76),
    w(0x597ad630a0a0a0a1, 0x0ce84aa469e26a7e, -78),
    w(0x597ad630a0a0a0a1, 0x0ce84aa469e26a7e, -80),
    w(0x3fea06b505050505, 0x09383550ddeade5a, -82),
    w(0x3aa301932d6f132d, 0x2f47a1d336f6185f, -86),
    w(0xb9835bfdb4cc3db5, 0x10e2b9cb6f0ebf8f, -88),
    w(0xbce4b9cc3dd02f27, 0x266060714238caa3, -92),
    w(0x0ac5403844ae6d47, 0x2aa3f9616606367d, -96),
};
pub const padeExpQWeights = [10]D38{
    w(0x0000000000000001, 0x0000000000000000, 0),
    w(0x0000000000000005, 0x0000000000000000, -1),
    w(0x3d5b8b8f0f0f0f0f, 0x08d9ccc8831ee9f0, -76),
    w(0x597ad630a0a0a0a1, 0x0ce84aa469e26a7e, -77),
    w(0x597ad630a0a0a0a1, 0x0ce84aa469e26a7e, -80),
    w(0x3fea06b505050505, 0x09383550ddeade5a, -81),
    w(0x3aa301932d6f132d, 0x2f47a1d336f6185f, -86),
    w(0xb9835bfdb4cc3db5, 0x10e2b9cb6f0ebf8f, -87),
    w(0xbce4b9cc3dd02f27, 0x266060714238caa3, -92),
    w(0x0ac5403844ae6d47, 0x2aa3f9616606367d, -95),
};
pub const padeExp10PWeights = [10]D38{
    w(0x0000000000000001, 0x0000000000000000, 0),
    w(0x807c96848fd5346e, 0x08a94f0cdd576cac, -74),
    w(0x21cc2113a7fd8d45, 0x2eed0a571e8de5b0, -76),
    w(0xf4e9363a62617bf3, 0x0fc1e71d7bcd64d7, -76),
    w(0x537b20eabe312f13, 0x2448678953f745ea, -78),
    w(0x560b758714d33fc3, 0x3bacac2d9d34d9d1, -80),
    w(0xfd639a8b96c97b33, 0x4676e43cf59484ef, -82),
    w(0xf0199ba9f1621e42, 0x39f250b64ef98cc1, -84),
    w(0x966b9d1214d97312, 0x1e530442c4685593, -86),
    w(0x53324cc0c47f6de9, 0x07c21ca062c8cf5b, -88),
};
pub const padeExp10QWeights = [10]D38{
    w(0x0000000000000001, 0x0000000000000000, 0),
    w(0x807c96848fd5346e, 0x08a94f0cdd576cac, -73),
    w(0x21cc2113a7fd8d45, 0x2eed0a571e8de5b0, -76),
    w(0xf4e9363a62617bf3, 0x0fc1e71d7bcd64d7, -75),
    w(0x537b20eabe312f13, 0x2448678953f745ea, -78),
    w(0x560b758714d33fc3, 0x3bacac2d9d34d9d1, -79),
    w(0xfd639a8b96c97b33, 0x4676e43cf59484ef, -82),
    w(0xf0199ba9f1621e42, 0x39f250b64ef98cc1, -83),
    w(0x966b9d1214d97312, 0x1e530442c4685593, -86),
    w(0x53324cc0c47f6de9, 0x07c21ca062c8cf5b, -87),
};
