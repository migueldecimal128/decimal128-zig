//! Comparisons against 10^p for the U320 primitives (nothing else in the library uses
//! them now; the D48 domain did): the digit count, and the residue of a
//! remainder against a power of ten or a general divisor. Every power of ten is read at
//! its own width from regions A/B (10^0..10^77) or region C (10^78..10^96); none is
//! built as a five-limb value.

const std = @import("std");
const verify = @import("../verify.zig").verify;
const residue = @import("residue.zig");
const Residue = residue.Residue;
const u320m = @import("u320.zig");
const U320 = u320m.U320;
const tables = @import("primitive_tables.zig");

/// -1, 0 or 1 as x <, ==, > 10^p, 0 <= p <= 96. Compares only the limbs 10^p
/// occupies; any nonzero limb of x above them makes x larger.
pub inline fn cmp_int_320_pow10(x: U320, p: i64) i64 {
    verify((p >= 0) and (p <= 96), "");
    if (p <= 38) {
        if ((x.v >> 128) != 0) {
            return 1;
        }
        const lo: u128 = @truncate(x.v);
        const t = tables.pow10U128(p).v;
        return if (lo < t) -1 else if (lo == t) 0 else 1;
    }
    if (p <= 77) {
        if ((x.v >> 256) != 0) {
            return 1;
        }
        const i = p - 39;
        const lo: u256 = @truncate(x.v);
        const t: u256 = (@as(u256, @as(u64, @bitCast(tables.pow10_256_dw3(i)))) << 192) |
            (@as(u256, @as(u64, @bitCast(tables.pow10_256_dw2(i)))) << 128) |
            (@as(u256, @as(u64, @bitCast(tables.pow10_256_dw1(i)))) << 64) |
            @as(u256, @as(u64, @bitCast(tables.pow10_256_dw0(i))));
        return if (lo < t) -1 else if (lo == t) 0 else 1;
    }
    return u320m.cmp_int_320x320(x, U320{ .v = tables.pow10U320(p - 78) });
}

/// Decimal digit count; 0 for x == 0 (as digitLen_int_128). The bit-length
/// estimate picks 10^lo, and the comparison runs at that power's width.
pub inline fn digitLen_320(x: U320) i64 {
    const bits = u320m.bitLen_int_320(x);
    if (bits == 0) {
        return 0;
    }
    const lo = (bits * 1233) >> 12; // <= 96 for bits <= 320
    return if (cmp_int_320_pow10(x, lo) < 0) lo else lo + 1;
}

/// Residue of `rem` against 10^p, 0 <= rem < 10^p, p <= 48: for the add/sub
/// paths where the smaller operand drops entirely. rem < 10^48 < 2^160, so 2*rem
/// and 10^p both fit three limbs.
pub fn residueFromRemainderPow10_320(rem: U320, p: i64) Residue {
    verify((p >= 0) and (p <= 48), "");
    verify(cmp_int_320_pow10(rem, p) < 0, "rem >= 10^p");
    if (rem.isZero()) {
        return residue.RESIDUE_EXACT;
    }
    const c = cmp_int_320_pow10(u320m.add_320_320x320(rem, rem), p);
    if (c < 0) {
        return residue.RESIDUE_LT_HALF;
    }
    if (c == 0) {
        return residue.RESIDUE_HALF;
    }
    return residue.RESIDUE_GT_HALF;
}

/// Residue of `rem` against a general divisor, 0 <= rem < divisor <= 10^96 (so
/// 2*rem < 2^320), as the former D48 divide's remainder.
pub fn residueFromRemainderDivisor_320(rem: U320, divisor: U320) Residue {
    verify(u320m.isLt_bool_320x320(rem, divisor), "rem >= divisor");
    if (rem.isZero()) {
        return residue.RESIDUE_EXACT;
    }
    const c = u320m.cmp_int_320x320(u320m.add_320_320x320(rem, rem), divisor);
    if (c < 0) {
        return residue.RESIDUE_LT_HALF;
    }
    if (c == 0) {
        return residue.RESIDUE_HALF;
    }
    return residue.RESIDUE_GT_HALF;
}
