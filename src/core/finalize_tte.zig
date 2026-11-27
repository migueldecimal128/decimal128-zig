//! The reciprocals of 10^j, j in [1, 76], for the ties-to-even roundings that divide a
//! wide value by a power of ten in one multiply (d128_multiply_tte, d128_add_tte,
//! d128_fma_tte; GoUbdKernelGapWorkOrder.md L1, L5, FMA).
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
//! The helpers are inline fns: Go writes them into their callers by hand (its inliner
//! stops at cost 80); Zig keeps them shared (WorkOrder section 5). mul64/add64/sub64
//! are Go's bits.Mul64/Add64/Sub64, so the ties-to-even kernels read as the Go
//! reference does.

const tables = @import("../primitive/primitive_tables.zig");

/// RECIP10_128_M[(j<<1)+0..1] is m = floor(2^(128+s) / 10^j), lo/hi dwords, for j in
/// [1, 76]; RECIP10_128_S[j] is its s. Index 0 and the padding are unused; every
/// index is masked, so each read is provably in bounds.
pub const RECIP10_128_M = [256]i64{
    0,                    0,                  -7378697629483820647, 1844674407370955161,
    2951479051793528258,  184467440737095516, -1328165573307087717, 147573952589676412,
    -5814413732033250670, 236118324143482260, -8340879800368510859, 188894659314785808,
    -2983355025552898364, 151115727451828646, -1084019226142727059, 241785163922925834,
    -867215380914181648,  193428131138340667, 6684925324752475328,  154742504910672534,
    -372165924621770444,  247588007857076054, -297732739697416355,  198070406285660843,
    3451162622983977239,  158456325028528675, 5521860196774363582,  253530120045645880,
    4417488157419490866,  202824096036516704, 7223339340677503016,  162259276829213363,
    7867994130342094502,  259614842926741381, 2605046489531765279,  207691874341393105,
    2084037191625412223,  166153499473114484, -7733586937625071413, 265845599156983174,
    -6186869550100057130, 212676479325586539, -4949495640080045704, 170141183460469231,
    -4229844209386162804, 272225893536750770, -7073224182250840566, 217780714829400616,
    5409467098425058517,  174224571863520493, 4965798542738183304,  278759314981632789,
    7661987648932456966,  223007451985306231, 2440241304404055249,  178405961588244985,
    3904386087046488399,  285449538541191976, -565839945104719604,  228359630832953580,
    -4142020770825686006, 182687704666362864, -3313616616660548805, 146150163733090291,
    -1612437771914967765, 233840261972944466, -8668647847015794858, 187072209578355573,
    -3245569462870725564, 149657767662684458, 2185786488890659745,  239452428260295134,
    5437978005854438119,  191561942608236107, -3028315224800270151, 153249554086588885,
    6222742084545298728,  245199286538542217, -2400503961847581664, 196159429230833773,
    1768945645263844992,  156927543384667019, -8237733411803578982, 251084069415467230,
    8167208529524778107,  200867255532373784, -8223628435347818807, 160693804425899027,
    1599589762411131201,  257110087081438444, 4969020624670815284,  205688069665150755,
    3975216499736652227,  164550455732120604, -4707700044647087406, 263280729171392966,
    7301886408508061045,  210624583337114373, -5226537317419282134, 168499666669691498,
    -983762078387030767,  269599466671506397, 6591687966774196032,  215679573337205118,
    -5794696070806374144, 172543658669764094, 9175230360419352986,  276069853871622551,
    3650835473593572066,  220855883097298041, -768680435867052671,  176684706477838432,
    -4919237512129194596, 282695530364541492, 3443307619780464969,  226156424291633194,
    6443994910566282299,  180925139433306555, 5155195928453025839,  144740111546645244,
    -2819732958700889627, 231584178474632390, -5945135181702622025, 185267342779705912,
    2622589484121723026,  148213874223764730, 4196143174594756842,  237142198758023568,
    -7711131904549925496, 189713759006418854, -6168905523639940397, 151771007205135083,
    -2491551208340083988, 242833611528216133, 1696107848069843132,  194266889222572907,
    -6021811351027946141, 155413511378058325, 1433148282581017145,  248661618204893321,
    -2542830188677096607, 198929294563914656, 9033782293284053684,  159143435651131725,
    -3992692404455065722, 254629497041810760, -6883502738305962901, 203703597633448608,
    -1817453375902859997, 162962878106758886, 781423413297334328,   260740604970814219,
    4314487545379777785,  208592483976651375, 0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
    0,                    0,                  0,                    0,
};

pub const RECIP10_128_S = [128]u8{
    0,   0,   0,   3,   7,   10,  13,  17,  20,  23,  27,  30,  33,  37,  40,  43,
    47,  50,  53,  57,  60,  63,  67,  70,  73,  77,  80,  83,  87,  90,  93,  96,
    100, 103, 106, 110, 113, 116, 120, 123, 126, 130, 133, 136, 140, 143, 146, 150,
    153, 156, 160, 163, 166, 170, 173, 176, 180, 183, 186, 189, 193, 196, 199, 203,
    206, 209, 213, 216, 219, 223, 226, 229, 233, 236, 239, 243, 246, 0,   0,   0,
    0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
    0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
    0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
};

/// The (hi, lo) words of a product.
pub const HiLo = struct { hi: u64, lo: u64 };
/// A word and its carry or borrow (0 or 1).
pub const WordCarry = struct { v: u64, c: u64 };

/// a * b as (hi, lo): Go's bits.Mul64.
pub inline fn mul64(a: u64, b: u64) HiLo {
    const p = @as(u128, a) * @as(u128, b);
    return .{ .hi = @truncate(p >> 64), .lo = @truncate(p) };
}

/// a + b + c and its carry: Go's bits.Add64, c in {0, 1}.
pub inline fn add64(a: u64, b: u64, c: u64) WordCarry {
    // In u128, not @addWithOverflow: the overflow tuples were spilled to the stack.
    const t = @as(u128, a) + @as(u128, b) + @as(u128, c);
    return .{ .v = @truncate(t), .c = @truncate(t >> 64) };
}

/// a - b - c and its borrow: Go's bits.Sub64, c in {0, 1}.
pub inline fn sub64(a: u64, b: u64, c: u64) WordCarry {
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
    if (p1 != 0) n = 64 + bitLen_u64(p1);
    if (p2 != 0) n = 128 + bitLen_u64(p2);
    if (p3 != 0) n = 192 + bitLen_u64(p3);
    const t = (n * 1233) >> 12;
    const w = pow10_4(t);
    var b = sub64(p0, w[0], 0).c;
    b = sub64(p1, w[1], b).c;
    b = sub64(p2, w[2], b).c;
    b = sub64(p3, w[3], b).c;
    return t + 1 - @as(i64, @intCast(b));
}

/// The quotient and remainder of a division by 10^j.
pub const QuotRem = struct { q0: u64, q1: u64, r0: u64, r1: u64, r2: u64 = 0, r3: u64 = 0 };

/// divRemPow10_recip128 returns (hi:lo) / 10^j and its remainder, for j in [1, 34] and
/// a quotient below 2^120, by the reciprocal above and one correction.
pub inline fn divRemPow10_recip128(lo: u64, hi: u64, j: i64) QuotRem {
    const d0 = p10lo(j);
    const d1 = p10hi(j);
    const s: i64 = RECIP10_128_S[@intCast(j & 63)];
    const sh = s & 63;
    var a0 = shr64(lo, sh) | shl64(hi, 64 - sh);
    var a1 = shr64(hi, sh);
    if (s >= 64) {
        a0 = shr64(hi, sh);
        a1 = 0;
    }
    const m0: u64 = @bitCast(RECIP10_128_M[@intCast((j << 1) & 127)]);
    const m1: u64 = @bitCast(RECIP10_128_M[@intCast(((j << 1) | 1) & 127)]);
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
pub inline fn divRemPow10_256(p0: u64, p1: u64, p2: u64, p3: u64, j: i64) QuotRem {
    const dd = pow10_4(j);
    const d0 = dd[0];
    const d1 = dd[1];
    const d2 = dd[2];
    const d3 = dd[3];
    // a = p >> s, below 2^127: words w and w + 1 of p shifted by sh (s < 248, so w <= 3;
    // the words past p3 are zero).
    const s: i64 = RECIP10_128_S[@intCast(j & 127)];
    const w: usize = @intCast(s >> 6);
    const sh = s & 63;
    const u = [6]u64{ p0, p1, p2, p3, 0, 0 };
    const a0 = shr64(u[w], sh) | shl64(u[w + 1], 64 - sh);
    const a1 = shr64(u[w + 1], sh) | shl64(u[w + 2], 64 - sh);
    const m0: u64 = @bitCast(RECIP10_128_M[@intCast((j << 1) & 255)]);
    const m1: u64 = @bitCast(RECIP10_128_M[@intCast(((j << 1) | 1) & 255)]);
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
