//! Möller & Granlund reciprocal-divide wrappers (consumed by core), replacing
//! Knuth Algorithm D for x > 2^128, y > 2^64. Two wrappers, deliberately
//! distinct: the divide hot path needs only a <=128-bit quotient (D128 contract)
//! → the branch-light 2-step div_256_128_q128r128_mg; sqrt / D38 consume the full
//! U256 quotient → the div_256_128_q256r128_mg schoolbook loop. Do NOT collapse
//! one into the other. (Normalized dividend limbs are named w0..w4 — `u0`..`u4`
//! are Zig primitive integer type names.)

const std = @import("std");
const Quot128Rem128 = @import("quot128_rem128.zig").Quot128Rem128;
const Quot256Rem128 = @import("quot256_rem128.zig").Quot256Rem128;
const U128 = @import("u128.zig").U128;
const U256 = @import("u256.zig").U256;
const clz_int_64 = @import("tier0.zig").clz_int_64;
const cmp_int_128x128 = @import("u128_arith.zig").cmp_int_128x128;
const mg = @import("reciprocal_div_mg.zig");
const verify = @import("../verify.zig").verify;

inline fn sh6(n: i64) u6 {
    return @intCast(n);
}

/// 256/128 → <=128-bit quotient (the D128 divide hot path): x > 2^128, y > 2^64,
/// quotient <= 2^128. One reciprocal build + two DIV3BY2 steps.
pub fn div_256_128_q128r128_mg(x: U256, y: U128) Quot128Rem128 {
    verify(y.dw1() != 0, "");

    const shift = clz_int_64(y.dw1()); // 0..63 (y.dw1 != 0)
    const y0: u64 = @bitCast(y.dw0());
    const y1: u64 = @bitCast(y.dw1());
    var d0: u64 = undefined;
    var d1: u64 = undefined;
    if (shift == 0) {
        d0 = y0;
        d1 = y1;
    } else {
        d0 = y0 << sh6(shift);
        d1 = (y1 << sh6(shift)) | (y0 >> sh6(64 - shift));
    }
    const v = mg.vReciprocal_64_128_mg(@bitCast(d1), @bitCast(d0));

    const x0: u64 = @bitCast(x.dw0());
    const x1: u64 = @bitCast(x.dw1());
    const x2: u64 = @bitCast(x.dw2());
    const x3: u64 = @bitCast(x.dw3());
    var w0: u64 = undefined;
    var w1: u64 = undefined;
    var w2: u64 = undefined;
    var w3: u64 = undefined;
    var w4: u64 = undefined;
    if (shift == 0) {
        w0 = x0;
        w1 = x1;
        w2 = x2;
        w3 = x3;
        w4 = 0;
    } else {
        const rs = sh6(64 - shift);
        w0 = x0 << sh6(shift);
        w1 = (x1 << sh6(shift)) | (x0 >> rs);
        w2 = (x2 << sh6(shift)) | (x1 >> rs);
        w3 = (x3 << sh6(shift)) | (x2 >> rs);
        w4 = x3 >> rs;
    }
    verify(w4 == 0, "quotient exceeds 128 bits");
    verify(cmp_int_128x128(@bitCast(w2), @bitCast(w3), @bitCast(d0), @bitCast(d1)) < 0, "quotient exceeds 128 bits (qh)");

    const s1 = mg.divRem_q64r128_192x128x64_v_mg(@bitCast(w3), @bitCast(w2), @bitCast(w1), @bitCast(d1), @bitCast(d0), v);
    const qHi: u64 = @bitCast(s1.quotDw0);
    var remLo: u64 = @bitCast(s1.remDw0);
    var remHi: u64 = @bitCast(s1.remDw1);

    const s2 = mg.divRem_q64r128_192x128x64_v_mg(@bitCast(remHi), @bitCast(remLo), @bitCast(w0), @bitCast(d1), @bitCast(d0), v);
    const qLo: u64 = @bitCast(s2.quotDw0);
    remLo = @bitCast(s2.remDw0);
    remHi = @bitCast(s2.remDw1);

    var remainderLo: u64 = undefined;
    var remainderHi: u64 = undefined;
    if (shift == 0) {
        remainderLo = remLo;
        remainderHi = remHi;
    } else {
        remainderLo = (remLo >> sh6(shift)) | (remHi << sh6(64 - shift));
        remainderHi = remHi >> sh6(shift);
    }
    return Quot128Rem128.new(@bitCast(qLo), @bitCast(qHi), @bitCast(remainderLo), @bitCast(remainderHi));
}

/// 256/128 → full quotient (sqrt / D38), up to ~192 bits. Schoolbook over the
/// 5-limb dividend / 2-limb divisor: the top two limbs give the 2^192 digit
/// (qh in {0,1}), then one DIV3BY2 per lower limb.
pub fn div_256_128_q256r128_mg(x: U256, y: U128) Quot256Rem128 {
    verify(y.dw1() != 0, "");
    const shift = clz_int_64(y.dw1()); // 0..63
    const y0: u64 = @bitCast(y.dw0());
    const y1: u64 = @bitCast(y.dw1());
    var d0: u64 = undefined;
    var d1: u64 = undefined;
    if (shift == 0) {
        d0 = y0;
        d1 = y1;
    } else {
        d0 = y0 << sh6(shift);
        d1 = (y1 << sh6(shift)) | (y0 >> sh6(64 - shift));
    }
    const v = mg.vReciprocal_64_128_mg(@bitCast(d1), @bitCast(d0));

    const x0: u64 = @bitCast(x.dw0());
    const x1: u64 = @bitCast(x.dw1());
    const x2: u64 = @bitCast(x.dw2());
    const x3: u64 = @bitCast(x.dw3());
    var w0: u64 = undefined;
    var w1: u64 = undefined;
    var w2: u64 = undefined;
    var w3: u64 = undefined;
    var w4: u64 = undefined;
    if (shift == 0) {
        w0 = x0;
        w1 = x1;
        w2 = x2;
        w3 = x3;
        w4 = 0;
    } else {
        const rs = sh6(64 - shift);
        w0 = x0 << sh6(shift);
        w1 = (x1 << sh6(shift)) | (x0 >> rs);
        w2 = (x2 << sh6(shift)) | (x1 >> rs);
        w3 = (x3 << sh6(shift)) | (x2 >> rs);
        w4 = x3 >> rs;
    }

    // Top two limbs (w4:w3) → 2^192 quotient digit qh in {0,1}.
    var remLo: u64 = undefined;
    var remHi: u64 = undefined;
    var qh: u64 = undefined;
    if (cmp_int_128x128(@bitCast(w3), @bitCast(w4), @bitCast(d0), @bitCast(d1)) >= 0) {
        remLo = w3 -% d0;
        remHi = w4 -% d1 -% @as(u64, @intFromBool(w3 < d0)); // borrow
        qh = 1;
    } else {
        remLo = w3;
        remHi = w4;
        qh = 0;
    }

    const s2 = mg.divRem_q64r128_192x128x64_v_mg(@bitCast(remHi), @bitCast(remLo), @bitCast(w2), @bitCast(d1), @bitCast(d0), v);
    const q2: u64 = @bitCast(s2.quotDw0);
    remLo = @bitCast(s2.remDw0);
    remHi = @bitCast(s2.remDw1);

    const s1 = mg.divRem_q64r128_192x128x64_v_mg(@bitCast(remHi), @bitCast(remLo), @bitCast(w1), @bitCast(d1), @bitCast(d0), v);
    const q1: u64 = @bitCast(s1.quotDw0);
    remLo = @bitCast(s1.remDw0);
    remHi = @bitCast(s1.remDw1);

    const s0 = mg.divRem_q64r128_192x128x64_v_mg(@bitCast(remHi), @bitCast(remLo), @bitCast(w0), @bitCast(d1), @bitCast(d0), v);
    const q0: u64 = @bitCast(s0.quotDw0);
    remLo = @bitCast(s0.remDw0);
    remHi = @bitCast(s0.remDw1);

    var remainderLo: u64 = undefined;
    var remainderHi: u64 = undefined;
    if (shift == 0) {
        remainderLo = remLo;
        remainderHi = remHi;
    } else {
        remainderLo = (remLo >> sh6(shift)) | (remHi << sh6(64 - shift));
        remainderHi = remHi >> sh6(shift);
    }
    return Quot256Rem128.new(@bitCast(q0), @bitCast(q1), @bitCast(q2), @bitCast(qh), @bitCast(remainderLo), @bitCast(remainderHi));
}

const expectEqual = std.testing.expectEqual;

test "q128 wrapper vs native division" {
    // x > 2^128, y > 2^64, quotient <= 2^128 (x ~ 2^156, y ~ 2^80 → q ~ 2^76).
    const x = U256.from_hi_lo(0x0000_0000_1234_5678, 0xFEDC_BA98_7654_3210_0F0F_0F0F_0F0F_0F0F);
    const y = U128{ .v = (@as(u128, 0x0000_0000_0000_ABCD) << 64) | 0xEF01_2345_6789_ABCD };
    const qr = div_256_128_q128r128_mg(x, y);
    const q = (@as(u128, @as(u64, @bitCast(qr.quotDw1))) << 64) | @as(u128, @as(u64, @bitCast(qr.quotDw0)));
    const r = (@as(u128, @as(u64, @bitCast(qr.remDw1))) << 64) | @as(u128, @as(u64, @bitCast(qr.remDw0)));
    try expectEqual(@as(u128, @truncate(x.v / y.v)), q);
    try expectEqual(@as(u128, @truncate(x.v % y.v)), r);
}

test "q256 full-quotient wrapper vs native division" {
    // Larger quotient (> 128 bits): x near 2^250, y just over 2^64.
    const x = U256{ .v = (@as(u256, 1) << 250) + 123456789 };
    const y = U128{ .v = (@as(u128, 1) << 65) + 99 };
    const qr = div_256_128_q256r128_mg(x, y);
    const q = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3).v;
    const r = (@as(u128, @as(u64, @bitCast(qr.remDw1))) << 64) | @as(u128, @as(u64, @bitCast(qr.remDw0)));
    try expectEqual(x.v / y.v, q);
    try expectEqual(@as(u128, @truncate(x.v % y.v)), r);
}
