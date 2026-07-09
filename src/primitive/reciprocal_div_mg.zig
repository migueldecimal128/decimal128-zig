//! Möller & Granlund 2011 ("Improved division by invariant integers") reciprocal
//! division primitives (tier-1, like barrettStep). Each division STEP estimates a
//! quotient word by multiplying the numerator by a precomputed reciprocal v, then
//! applies <=2 compare-subtract corrections — no hardware divide in the step. One
//! 128÷64 divide remains in the reciprocal build (vReciprocal_*). Native u128
//! (D-Z2).
//!
//! Algorithm numbering (M&G): Alg. 3 = single-word reciprocal; Alg. 4 = DIV2BY1
//! (2-word / 1-word); Alg. 5 = DIV3BY2 (3-word / 2-word).

const std = @import("std");
const Quot64Rem64 = @import("quot64_rem64.zig").Quot64Rem64;
const Quot64Rem128 = @import("quot64_rem128.zig").Quot64Rem128;

const U64_MAX: u64 = ~@as(u64, 0);

// --- Single-word reciprocal (M&G Alg. 3, GMP invert_limb) ---

/// Reciprocal v of a normalized 1-word divisor d (top bit set):
/// v = floor((2^128 − 1) / d) − 2^64. The value DIV2BY1 (Alg. 4) consumes.
pub fn vReciprocal_64_64_mg(d: i64) i64 {
    const ud: u64 = @bitCast(d);
    const x: u64 = (0 -% ud) -% 1; // < ud since ud is normalized (>= 2^63)
    const num: u128 = (@as(u128, x) << 64) | @as(u128, U64_MAX);
    return @bitCast(@as(u64, @truncate(num / @as(u128, ud))));
}

// --- Two-word reciprocal (extends Alg. 3; GMP invert_pi1) ---

/// Reciprocal v of the normalized 2-word divisor (d1:d0) (d1's top bit set).
/// The value DIV3BY2 (Alg. 5) consumes. One 128÷64 divide.
pub fn vReciprocal_64_128_mg(d1in: i64, d0in: i64) i64 {
    const d1: u64 = @bitCast(d1in);
    const d0: u64 = @bitCast(d0in);
    const x: u64 = (0 -% d1) -% 1; // < d1 since d1 is normalized
    var v: u64 = @truncate(((@as(u128, x) << 64) | @as(u128, U64_MAX)) / @as(u128, d1));
    var p: u64 = d1 *% v +% d0;
    if (p < d0) {
        v -%= 1;
        if (p >= d1) {
            v -%= 1;
            p -%= d1;
        }
        p -%= d1;
    }
    const t: u128 = @as(u128, d0) * @as(u128, v);
    const t1: u64 = @truncate(t >> 64);
    const t0: u64 = @truncate(t);
    p +%= t1;
    if (p < t1) {
        v -%= 1;
        if ((p >= d1) and ((p > d1) or (t0 >= d0))) {
            v -%= 1;
        }
    }
    return @bitCast(v);
}

// --- 2-by-1 word division (M&G Alg. 4, GMP udiv_qrnnd_preinv) ---

/// Divide the 2-word numerator (u1:u0) by the normalized 1-word divisor d using
/// the precomputed reciprocal v. Requires u1 < d. No hardware divide.
pub fn divRem_q64r64_128x64x64_v_mg(nHiIn: i64, nLoIn: i64, din: i64, vin: i64) Quot64Rem64 {
    const nHi: u64 = @bitCast(nHiIn);
    const nLo: u64 = @bitCast(nLoIn);
    const d: u64 = @bitCast(din);
    const v: u64 = @bitCast(vin);
    const prod: u128 = @as(u128, nHi) * @as(u128, v);
    const pHi: u64 = @truncate(prod >> 64);
    const pLo: u64 = @truncate(prod);
    const qfull: u128 = ((@as(u128, pHi) << 64) | pLo) + ((@as(u128, nHi) << 64) | nLo);
    var q: u64 = @truncate(qfull >> 64);
    const q0: u64 = @truncate(qfull);
    q +%= 1;
    var r: u64 = nLo -% q *% d;
    if (r > q0) {
        q -%= 1;
        r +%= d;
    } // estimate one too large
    if (r >= d) {
        q +%= 1;
        r -%= d;
    } // still one short (rare)
    return Quot64Rem64.new(@bitCast(q), @bitCast(r));
}

// --- 3-by-2 word division (M&G Alg. 5, GMP udiv_qr_3by2) ---

/// Divide the 3-word numerator (n2:n1:n0) by the normalized 2-word divisor
/// (d1:d0) using the precomputed reciprocal v. Requires (n2:n1) < (d1:d0). No
/// hardware divide.
pub fn divRem_q64r128_192x128x64_v_mg(n2in: i64, n1in: i64, n0in: i64, d1in: i64, d0in: i64, vin: i64) Quot64Rem128 {
    const n2: u64 = @bitCast(n2in);
    const n1: u64 = @bitCast(n1in);
    const n0: u64 = @bitCast(n0in);
    const d1: u64 = @bitCast(d1in);
    const d0: u64 = @bitCast(d0in);
    const v: u64 = @bitCast(vin);
    const d: u128 = (@as(u128, d1) << 64) | d0;

    const prod: u128 = @as(u128, n2) * @as(u128, v);
    const pHi: u64 = @truncate(prod >> 64);
    const pLo: u64 = @truncate(prod);
    const qfull: u128 = ((@as(u128, pHi) << 64) | pLo) + ((@as(u128, n2) << 64) | n1);
    var q: u64 = @truncate(qfull >> 64);
    const q0: u64 = @truncate(qfull);

    const n10: u128 = (@as(u128, n1) << 64) | n0;
    var rem: u128 = n10 -% (@as(u128, q) *% d) -% d;
    q +%= 1;

    if (@as(u64, @truncate(rem >> 64)) >= q0) {
        q -%= 1;
        rem +%= d;
    } // estimate one too large
    if (rem >= d) {
        q +%= 1;
        rem -%= d;
    } // still one short (rare)
    return Quot64Rem128.new(@bitCast(q), @bitCast(@as(u64, @truncate(rem))), @bitCast(@as(u64, @truncate(rem >> 64))));
}

const expectEqual = std.testing.expectEqual;

test "DIV2BY1 against native division" {
    // Normalized divisor (top bit set).
    const d: u64 = 0xF000_0000_0000_0001;
    const v = vReciprocal_64_64_mg(@bitCast(d));
    // numHi < d.
    const numHi: u64 = 0x1234_5678_9ABC_DEF0;
    const numLo: u64 = 0xFEDC_BA98_7654_3210;
    const qr = divRem_q64r64_128x64x64_v_mg(@bitCast(numHi), @bitCast(numLo), @bitCast(d), v);
    const num: u128 = (@as(u128, numHi) << 64) | numLo;
    try expectEqual(@as(u64, @truncate(num / d)), @as(u64, @bitCast(qr.quotDw0)));
    try expectEqual(@as(u64, @truncate(num % d)), @as(u64, @bitCast(qr.remDw0)));
}

test "DIV3BY2 against native division" {
    const d1: u64 = 0x8000_0000_0000_0003;
    const d0: u64 = 0x0000_0000_0000_0007;
    const v = vReciprocal_64_128_mg(@bitCast(d1), @bitCast(d0));
    const d: u128 = (@as(u128, d1) << 64) | d0;
    // (n2:n1) < (d1:d0).
    const n2: u64 = 0x4000_0000_0000_0000;
    const n1: u64 = 0x1111_1111_1111_1111;
    const n0: u64 = 0x2222_2222_2222_2222;
    const qr = divRem_q64r128_192x128x64_v_mg(@bitCast(n2), @bitCast(n1), @bitCast(n0), @bitCast(d1), @bitCast(d0), v);
    // 192-bit numerator.
    const num: u256 = (@as(u256, n2) << 128) | (@as(u256, n1) << 64) | n0;
    const q_expect: u64 = @truncate(num / @as(u256, d));
    const r_expect: u128 = @truncate(num % @as(u256, d));
    try expectEqual(q_expect, @as(u64, @bitCast(qr.quotDw0)));
    const r_got: u128 = (@as(u128, @as(u64, @bitCast(qr.remDw1))) << 64) | @as(u128, @as(u64, @bitCast(qr.remDw0)));
    try expectEqual(r_expect, r_got);
}
