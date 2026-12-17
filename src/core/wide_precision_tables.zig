//! Constants of the wide-precision kernel, 12 words, least significant first, the top bit of
//! the last word set: decimal128-c core/src/WidePrecisionTables.h, from decimal128-c-libbid
//! 648b420 src/bid_wide_tables.h (make_wide_tables.py).

/// ln 2, 768 fraction bits
pub const WIDE_LN2 = [12]u64{
    0x256fa0ec7657f74b, 0xb9ea9bc3b136603b, 0x1acbda11317c387e, 0x3e96ca16224ae8c5,
    0x27573b291169b825, 0xed2eae35c1382144, 0x559552fb4afa1b10, 0xe7b876206debac98,
    0x8a0d175b8baafa2b, 0x40f343267298b62d, 0xc9e3b39803f2f6af, 0xb17217f7d1cf79ab,
};
