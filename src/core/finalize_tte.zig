// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The reciprocals of 10^j, j in [1, 76] (recip10_128_m / recip10_128_s, in
//! PrimitiveTables), for the ties-to-even roundings that divide a wide value by a power of
//! ten in one multiply (d128_multiply_tte, d128_add_tte, d128_fma_tte;
//! GoUbdKernelGapWorkOrder.md L1, L5, FMA).
//!
//! The division by d = 10^j (1 <= j <= 76) is by a reciprocal. With l = bitLen(d) - 1,
//! s = max(l - 6, 0) and m = floor(2^(128+s) / d), for a dividend p < d * 2^120 and
//! a = floor(p / 2^s), the estimate qe = floor(a * m / 2^128) is q = floor(p / d) or
//! q - 1:
//!   - a < 2^127: for s = l - 6, a < d * 2^(120-s) < 2^(l+1+120-l+6); for s = 0,
//!     d <= 100 < 2^7 and a = p < 2^127.
//!   - m < 2^125, since m <= 2^(128+s) / 2^l.
//!   - qe <= p / d, since a <= p / 2^s and m <= 2^(128+s) / d.
//!   - p / d - a * m / 2^128 < (a + m + 1) / 2^128 < 1, so q < qe + 2.
//! For j <= 34 the remainder p - qe * d is in [0, 2d), below 2^128 (2 * 10^34 < 2^115),
//! so it is exact from the low 128 bits alone, and one comparison with d corrects qe.
//! Past j = 34 (divRemPow10_256) the divisor and the remainder take four words; the
//! bound on m and the proof are unchanged. The quotients here are below
//! 10^34 + 1 < 2^120, inside the bound.
//!
//! mul64/add64/sub64 are Go's bits.Mul64/Add64/Sub64, so the ties-to-even kernels read
//! as the Go reference does.
//!
//! In Zig: the helpers are inline fns: Go writes them into their callers by hand (its
//! inliner stops at cost 80); Zig keeps them shared (WorkOrder section 5). A helper that
//! returns several words in Swift returns an anonymous struct with the tuple's field
//! names. shl64 / shr64 give 0 for a shift by 64, as Go's shifts do (Zig's reject it).

const tables = @import("../primitive/primitive_tables.zig");

/// a * b as (hi, lo): Go's bits.Mul64.
pub inline fn mul64(a: u64, b: u64) struct { hi: u64, lo: u64 } {
    const p = @as(u128, a) * @as(u128, b);
    return .{ .hi = @truncate(p >> 64), .lo = @truncate(p) };
}

/// a + b + c and its carry: Go's bits.Add64, c in {0, 1}.
pub inline fn add64(a: u64, b: u64, c: u64) struct { v: u64, c: u64 } {
    // In u128, not @addWithOverflow: the overflow tuples were spilled to the stack.
    const t = @as(u128, a) + @as(u128, b) + @as(u128, c);
    return .{ .v = @truncate(t), .c = @truncate(t >> 64) };
}

/// a - b - c and its borrow: Go's bits.Sub64, c in {0, 1}.
pub inline fn sub64(a: u64, b: u64, c: u64) struct { v: u64, c: u64 } {
    const t = @as(u128, a) -% @as(u128, b) -% @as(u128, c);
    return .{ .v = @truncate(t), .c = @as(u64, @truncate(t >> 64)) & 1 };
}

/// The number of significant bits of w (0 for 0): Go's bits.Len64.
pub inline fn bitLen_u64(w: u64) i64 {
    return 64 - @as(i64, @clz(w));
}

/// x << n for n in [0, 64]; 0 for n == 64, as Go's shift gives.
pub inline fn shl64(x: u64, n: i64) u64 {
    return if (n >= 64) 0 else x << @as(u6, @intCast(n));
}

/// x >> n for n in [0, 64]; 0 for n == 64.
pub inline fn shr64(x: u64, n: i64) u64 {
    return if (n >= 64) 0 else x >> @as(u6, @intCast(n));
}

pub inline fn p10lo(p: i64) u64 {
    return @bitCast(tables.pow10_128_dw0(p));
}
pub inline fn p10hi(p: i64) u64 {
    return @bitCast(tables.pow10_128_dw1(p));
}

/// pow10_64(k) = 10^k, k in [0, 19].
pub inline fn pow10_64(k: i64) u64 {
    return p10lo(k);
}

/// pow10_4 returns 10^t, t in [0, 77], as four words.
pub inline fn pow10_4(t: i64) [4]u64 {
    if (t <= 38) {
        return .{ p10lo(t), p10hi(t), 0, 0 };
    }
    return .{
        @bitCast(tables.pow10_256_dw0(t - 39)),
        @bitCast(tables.pow10_256_dw1(t - 39)),
        @bitCast(tables.pow10_256_dw2(t - 39)),
        @bitCast(tables.pow10_256_dw3(t - 39)),
    };
}

/// digitLen_u128 is the number of decimal digits of (hi:lo) (0 for 0): the estimate
/// from the bit length is the count or one short, and it is short exactly when the
/// value less 10^t does not borrow. No data-dependent branch.
pub inline fn digitLen_u128(lo: u64, hi: u64) i64 {
    const n = if (hi != 0) 64 + bitLen_u64(hi) else bitLen_u64(lo);
    const t = (n * 1233) >> 12;
    const b0 = sub64(lo, p10lo(t), 0);
    const b1 = sub64(hi, p10hi(t), b0.c);
    return t + 1 - @as(i64, @intCast(b1.c));
}

/// digitLen_u256 is the number of decimal digits of (p3:p2:p1:p0), at most 77 (0 for
/// 0): the estimate from the bit length is the count or one short, and it is short
/// exactly when the value less 10^t does not borrow. The bit length is taken by
/// selects: the values of one band vary in which word is the top one.
pub inline fn digitLen_u256(p0: u64, p1: u64, p2: u64, p3: u64) i64 {
    var n = bitLen_u64(p0);
    n = if (p1 != 0) 64 + bitLen_u64(p1) else n;
    n = if (p2 != 0) 128 + bitLen_u64(p2) else n;
    n = if (p3 != 0) 192 + bitLen_u64(p3) else n;
    const t = (n * 1233) >> 12;
    const w = pow10_4(t);
    var b = sub64(p0, w[0], 0).c;
    b = sub64(p1, w[1], b).c;
    b = sub64(p2, w[2], b).c;
    b = sub64(p3, w[3], b).c;
    return t + 1 - @as(i64, @intCast(b));
}

/// divRemPow10_recip128 returns (hi:lo) / 10^j and its remainder, for j in [1, 34] and
/// a quotient below 2^120, by the reciprocal above and one correction.
pub inline fn divRemPow10_recip128(lo: u64, hi: u64, j: i64) struct { q0: u64, q1: u64, r0: u64, r1: u64 } {
    const d0 = p10lo(j);
    const d1 = p10hi(j);
    const s = tables.recip10_128_s(j & 63);
    const sh = s & 63;
    var a0 = shr64(lo, sh) | shl64(hi, 64 - sh);
    var a1 = shr64(hi, sh);
    if (s >= 64) {
        a0 = shr64(hi, sh);
        a1 = 0;
    }
    const m0 = tables.recip10_128_m((j << 1) & 127);
    const m1 = tables.recip10_128_m(((j << 1) | 1) & 127);
    const h00 = mul64(a0, m0);
    const h01 = mul64(a0, m1);
    const h10 = mul64(a1, m0);
    const h11 = mul64(a1, m1);
    const mid = add64(h00.hi, h01.lo, 0);
    const c2 = add64(mid.v, h10.lo, 0).c;
    const qa = add64(h01.hi, h10.hi, mid.c);
    const qb = add64(qa.v, h11.lo, c2);
    var qv0 = qb.v;
    var qv1 = h11.hi +% qa.c +% qb.c;
    const rp = mul64(qv0, d0);
    const rh = rp.hi +% qv0 *% d1 +% qv1 *% d0;
    const r0 = sub64(lo, rp.lo, 0);
    const r1 = sub64(hi, rh, r0.c);
    const lt0 = sub64(r0.v, d0, 0);
    const lt = sub64(r1.v, d1, lt0.c).c;
    const ge = lt ^ 1; // 1 when the remainder reaches d
    const qc = add64(qv0, ge, 0);
    qv0 = qc.v;
    qv1 +%= qc.c;
    const s0 = sub64(r0.v, d0 & (0 -% ge), 0);
    const s1 = sub64(r1.v, d1 & (0 -% ge), s0.c);
    return .{ .q0 = qv0, .q1 = qv1, .r0 = s0.v, .r1 = s1.v };
}

/// divRemPow10_256 returns (p3:p2:p1:p0) / 10^j and the remainder, for j in [1, 76] and
/// a quotient below 2^120: the reciprocal above, with the divisor and the remainder in
/// four words, and one correction.
pub inline fn divRemPow10_256(p0: u64, p1: u64, p2: u64, p3: u64, j: i64) struct { q0: u64, q1: u64, r0: u64, r1: u64, r2: u64, r3: u64 } {
    const dd = pow10_4(j);
    const d0 = dd[0];
    const d1 = dd[1];
    const d2 = dd[2];
    const d3 = dd[3];
    // a = p >> s, below 2^127: words w and w + 1 of p shifted by sh (s < 248, so w <= 3;
    // the words past p3 are zero).
    const s = tables.recip10_128_s(j & 127);
    const w = s >> 6;
    const sh = s & 63;
    const uw0 = if (w == 0) p0 else if (w == 1) p1 else if (w == 2) p2 else p3;
    const uw1 = if (w == 0) p1 else if (w == 1) p2 else if (w == 2) p3 else 0;
    const uw2 = if (w == 0) p2 else if (w == 1) p3 else 0;
    const a0 = shr64(uw0, sh) | shl64(uw1, 64 - sh);
    const a1 = shr64(uw1, sh) | shl64(uw2, 64 - sh);
    const m0 = tables.recip10_128_m((j << 1) & 255);
    const m1 = tables.recip10_128_m(((j << 1) | 1) & 255);
    const h00 = mul64(a0, m0);
    const h01 = mul64(a0, m1);
    const h10 = mul64(a1, m0);
    const h11 = mul64(a1, m1);
    const mid = add64(h00.hi, h01.lo, 0);
    const c2 = add64(mid.v, h10.lo, 0).c;
    const qa = add64(h01.hi, h10.hi, mid.c);
    const qb = add64(qa.v, h11.lo, c2);
    var q0 = qb.v;
    var q1 = h11.hi +% qa.c +% qb.c;
    // r = p - q * d, modulo 2^256.
    const t = mul64(q0, d0);
    const g1 = mul64(q0, d1);
    const g2 = mul64(q0, d2);
    const e1 = mul64(q1, d0);
    const e2 = mul64(q1, d1);
    var x1 = add64(t.hi, g1.lo, 0);
    var x2 = add64(g1.hi, g2.lo, x1.c);
    var x3 = g2.hi +% q0 *% d3 +% x2.c;
    x1 = add64(x1.v, e1.lo, 0);
    x2 = add64(x2.v, e1.hi, x1.c);
    x3 +%= x2.c;
    x2 = add64(x2.v, e2.lo, 0);
    x3 = x3 +% e2.hi +% q1 *% d2 +% x2.c;
    var r0 = sub64(p0, t.lo, 0);
    var r1 = sub64(p1, x1.v, r0.c);
    var r2 = sub64(p2, x2.v, r1.c);
    var r3 = sub64(p3, x3, r2.c);
    var lt = sub64(r0.v, d0, 0).c;
    lt = sub64(r1.v, d1, lt).c;
    lt = sub64(r2.v, d2, lt).c;
    lt = sub64(r3.v, d3, lt).c;
    const ge = lt ^ 1; // 1 when the remainder reaches d
    const qc = add64(q0, ge, 0);
    q0 = qc.v;
    q1 +%= qc.c;
    const mask = 0 -% ge;
    r0 = sub64(r0.v, d0 & mask, 0);
    r1 = sub64(r1.v, d1 & mask, r0.c);
    r2 = sub64(r2.v, d2 & mask, r1.c);
    r3 = sub64(r3.v, d3 & mask, r2.c);
    return .{ .q0 = q0, .q1 = q1, .r0 = r0.v, .r1 = r1.v, .r2 = r2.v, .r3 = r3.v };
}
