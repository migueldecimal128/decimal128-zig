//! hashKey, a non-computational operation: the canonical hash key of a value
//! (WrapperLayer.md Section 4.2). Two values have equal keys exactly when they
//! compare equal under IEEE ==, or are both NaN. The wrapper hashes the key,
//! never the stored words.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const strip_s128sc_128 = @import("../primitive/u128_strip.zig").strip_s128sc_128;
const verify = @import("../verify.zig").verify;

// Tags of a HashKey: the kind and the sign in one field. A finite tag is the
// sign bit, so it is HASHKEY_POS or HASHKEY_NEG; an infinity's tag is
// HASHKEY_POS_INF plus the sign bit.
pub const HASHKEY_POS: i64 = 0; // a positive finite value, or any zero
pub const HASHKEY_NEG: i64 = 1; // a negative non-zero finite value
pub const HASHKEY_POS_INF: i64 = 2; // +inf
pub const HASHKEY_NEG_INF: i64 = 3; // -inf
pub const HASHKEY_NAN: i64 = 4; // a NaN, quiet or signaling, of either sign

// 5^-1 mod 2^64: n * INV5_64 mod 2^64 maps the multiples of 5 below 2^64 onto
// [0, MAX_QUOT5_64] and nothing else there.
const INV5_64: u64 = 0xCCCC_CCCC_CCCC_CCCD;

// floor((2^64-1)/5).
const MAX_QUOT5_64: u64 = 0x3333_3333_3333_3333;

// floor((2^64-1)/10).
const MAX_QUOT10_64: u64 = 0x1999_9999_9999_9999;

/// The canonical hash key of a value.
///
/// A non-zero finite value has its coefficient with all trailing zeros removed and
/// its exponent raised by their count, so every member of a cohort gives one key.
/// A zero gives the key of +0E+0, an infinity its sign alone and a NaN its kind
/// alone. The exponent is not capped by the format's range: the key is not an
/// encoding. The kind and the sign share the one `tag` field, so the key has four
/// fields.
pub const HashKey = struct {
    /// Coefficient bits 63..0; zero for zero, infinities and NaN.
    coeffDw0: i64,
    /// Coefficient bits 112..64; zero for zero, infinities and NaN.
    coeffDw1: i64,
    /// Exponent of the stripped coefficient; zero for zero, infinities and NaN.
    exp: i64,
    /// One of HASHKEY_POS .. HASHKEY_NAN.
    tag: i64,

    pub inline fn new(coeffDw0: i64, coeffDw1: i64, exp: i64, tag: i64) HashKey {
        return .{ .coeffDw0 = coeffDw0, .coeffDw1 = coeffDw1, .exp = exp, .tag = tag };
    }

    /// Whether two keys are equal, field by field.
    pub inline fn eql(a: HashKey, b: HashKey) bool {
        return (a.coeffDw0 == b.coeffDw0) and (a.coeffDw1 == b.coeffDw1) and (a.exp == b.exp) and (a.tag == b.tag);
    }
};

/// Returns the canonical hash key of `x`: equal keys exactly when
/// `d128_isEqual(x, y)`, or both are NaN.
///
/// Most coefficients end in a non-zero digit and are their own key, which one
/// modular-inverse divisibility test settles. A one-word coefficient `c` is a
/// multiple of 10 iff rotr(c * 5^-1 mod 2^64, 1) <= floor((2^64-1)/10): the rotate
/// moves bit 0 to bit 63, so an odd `c` fails the compare. A two-word coefficient
/// hi*2^64 + lo is = lo + hi + carry (mod 5), since 2^64 = 1 (mod 5) and a carry
/// out of lo + hi is 2^64 again; it is a multiple of 10 iff lo is even and that
/// sum is a multiple of 5. A multiple of 10 is stripped by
/// `u64StripAllTrailingZeroDigits` (one word) or `strip_s128sc_128` (two words).
pub fn d128_hashKey(x: D128) HashKey {
    if (!d.d128_isFinite(x)) {
        if (d.d128_isNAN(x)) {
            return HashKey.new(0, 0, 0, HASHKEY_NAN);
        }
        return HashKey.new(0, 0, 0, HASHKEY_POS_INF + d.d128_signBit(x));
    }
    const cDw0 = x.ubdLo64;
    const cDw1 = d.d128_hi49(x);
    if ((cDw0 | cDw1) == 0) {
        return HashKey.new(0, 0, 0, HASHKEY_POS);
    }
    const tag = d.d128_signBit(x);
    const exp = d.d128_qExp(x);
    if (cDw1 == 0) {
        const c: u64 = @bitCast(cDw0);
        if (std.math.rotr(u64, c *% INV5_64, 1) > MAX_QUOT10_64) {
            return HashKey.new(cDw0, 0, exp, tag);
        }
        const sc = u64StripAllTrailingZeroDigits(c);
        return HashKey.new(@bitCast(sc.stripped), 0, exp + sc.count, tag);
    }
    // Both tests are folded into one bit so the common exit takes no branch on
    // the parity of the coefficient.
    const sum = @addWithOverflow(@as(u64, @bitCast(cDw0)), @as(u64, @bitCast(cDw1)));
    const notMul5: i64 = if (((sum[0] +% sum[1]) *% INV5_64) > MAX_QUOT5_64) 1 else 0;
    if ((notMul5 | (cDw0 & 1)) != 0) {
        return HashKey.new(cDw0, cDw1, exp, tag);
    }
    const ss = strip_s128sc_128(cDw0, cDw1, 33);
    return HashKey.new(ss.strippedDw0, ss.strippedDw1, exp + ss.stripCount, tag);
}

const StrippedCount = struct { stripped: u64, count: i64 };

/// Removes every trailing zero digit of `c0`, a non-zero multiple of 10, and
/// returns the stripped value and the count removed. After the first division by
/// 10 at most 18 zeros remain, and exact tests at 10^16, 10^8, 10^4, 10^2 and 10,
/// each taken when it divides, remove any such count. Every divisor is a
/// constant, so each test is a multiplication.
fn u64StripAllTrailingZeroDigits(c0: u64) StrippedCount {
    verify((c0 != 0) and ((c0 % 10) == 0), "");
    var c = c0 / 10;
    var count: i64 = 1;
    if ((c % 10_000_000_000_000_000) == 0) {
        c /= 10_000_000_000_000_000;
        count += 16;
    }
    if ((c % 100_000_000) == 0) {
        c /= 100_000_000;
        count += 8;
    }
    if ((c % 10_000) == 0) {
        c /= 10_000;
        count += 4;
    }
    if ((c % 100) == 0) {
        c /= 100;
        count += 2;
    }
    if ((c % 10) == 0) {
        c /= 10;
        count += 1;
    }
    return .{ .stripped = c, .count = count };
}

/// Returns a 64-bit hash of `x` consistent with IEEE equality: equal hashes when
/// `d128_isEqual(x, y)`, and one hash for every NaN. It is a fixed function of
/// the value: the four fields of `d128_hashKey(x)` mixed by the murmur3 64-bit
/// finalizer, the same function as decimal128-c's `d128_hash64`.
pub fn d128_hash64(x: D128) u64 {
    const k = d128_hashKey(x);
    const exp32: u32 = @truncate(@as(u64, @bitCast(k.exp)));
    const tag32: u32 = @truncate(@as(u64, @bitCast(k.tag)));
    const expTag: u64 = (@as(u64, exp32) << 32) | tag32;
    var h = fmix64(@bitCast(k.coeffDw0));
    h = fmix64(h ^ @as(u64, @bitCast(k.coeffDw1)));
    return fmix64(h ^ expTag);
}

/// The murmur3 64-bit finalizer: every input bit affects every output bit.
inline fn fmix64(h0: u64) u64 {
    var h = h0;
    h ^= h >> 33;
    h *%= 0xFF51_AFD7_ED55_8CCD;
    h ^= h >> 33;
    h *%= 0xC4CE_B9FE_1A85_EC53;
    h ^= h >> 33;
    return h;
}
