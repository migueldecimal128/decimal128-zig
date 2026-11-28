//! IEEE 754 divide, divideInteger, and remainderTrunc / remainderNear.
//! `d128_divide_rnd_ctxnull` is the general divide body; the `_tte`, `_rnd` and `_ctx`
//! forms fold in rounding/context. divideInteger and the remainders never round: the
//! result is exact or NaN.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const finalize = @import("finalize.zig");
const mul_pow10 = @import("../primitive/mul_pow10.zig");
const tables = @import("../primitive/primitive_tables.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const arith = @import("../primitive/u128_arith.zig");
const Quot128Rem64 = @import("../primitive/quot128_rem64.zig").Quot128Rem64;
const divRem_q128r64_128x64 = @import("../primitive/u128_divrem.zig").divRem_q128r64_128x64;
const u256DivResidue_128 = @import("../primitive/u256_div.zig").u256DivResidue_128;
const u256DivRem_128 = @import("../primitive/u256_div.zig").u256DivRem_128;
const mul_256_128x128 = @import("../primitive/u256_mul.zig").mul_256_128x128;
const U256 = @import("../primitive/u256.zig").U256;
const strip_s128sc_128 = @import("../primitive/u128_strip.zig").strip_s128sc_128;
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const U128 = @import("../primitive/u128.zig").U128;
const toint = @import("d128_to_integral.zig");
const verify = @import("../verify.zig").verify;
const tte = @import("finalize_tte.zig");
const mul64 = tte.mul64;
const add64 = tte.add64;
const sub64 = tte.sub64;
const mg = @import("../primitive/reciprocal_div_mg.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}

/// d128_divide_tte is the ties-to-even divide without a context, in one frame for a
/// one-word divisor (GoUbdKernelGapWorkOrder.md L2, L3); everything else goes to
/// divideSlow_tte, which takes a two-word divisor in one more frame. Every other case
/// (a special or zero operand, an exponent that leaves the format, a quotient that
/// rounds up to 10^34) goes to d128_divide_rnd_ctxnull, which gives the same value
/// there.
///
///   - A power-of-ten divisor moves the point: the dividend, stripped of up to
///     digits(y) - 1 trailing zeros toward the preferred exponent.
///   - Otherwise the dividend is scaled by 10^k so that the quotient has exactly 34
///     digits (k from the digit counts and one branch-free compare), half of the
///     divisor is added, and the division is two steps of two words by one. The
///     rounded quotient is then the truncated one; a remainder equal to the half means
///     the division was exact (the quotient is stripped back toward the preferred
///     exponent), and a zero remainder with an even divisor is a tie (made even).
///   - The two steps divide by 32-bit halves on the hardware divider for a divisor
///     below 2^32, and otherwise by the Moller-Granlund reciprocal
///     (vReciprocal_64_64_mgNewton, no divide): a 128/64 divide is a software routine
///     on arm64.
pub fn d128_divide_tte(x: D128, y: D128) D128 {
    const a: u64 = @bitCast(x.ubdLo64);
    const xhi: u64 = @bitCast(d.d128_hi49(x));
    const b: u64 = @bitCast(y.ubdLo64);
    if (!d.bothFinite(x, y) or (d.d128_hi49(y) != 0) or (b == 0) or ((a | xhi) == 0)) {
        return divideSlow_tte(x, y);
    }
    const signBit = (x.ubdHi64 ^ y.ubdHi64) & (1 << 49); // the quotient's sign, at bit 49
    const exp = d.d128_qExp(x) - d.d128_qExp(y); // the preferred exponent
    const db = digitLen_word(b);

    if (b == tte.p10lo(db - 1)) {
        // A power of ten.
        var q0 = a;
        var q1 = xhi;
        var e = exp - (db - 1);
        if (db > 1) {
            const ss = strip_s128sc_128(@bitCast(a), @bitCast(xhi), db - 1);
            q0 = @bitCast(ss.strippedDw0);
            q1 = @bitCast(ss.strippedDw1);
            e += ss.stripCount;
        }
        if ((e < -6176) or (e > 6111)) {
            return d128_divide_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
        }
        return D128.new(@bitCast(q0), (e << 50) | signBit | @as(i64, @bitCast(q1)));
    }

    // An exact quotient of one-word operands, without the long division
    // (GoUbdKernelGapWorkOrder.md L3). With b = 2^tb * 5^fb * g, b divides a * 10^j for
    // some j exactly when g divides a; the least such j is then
    // max(tb - twos(a), fb - fives(a), 0), and a * 10^j / b is the result at j places
    // below the preferred exponent, already stripped. An inexact division leaves at the
    // test of g.
    if (xhi == 0) {
        const tb: i64 = @ctz(b);
        const fv = fives_64(b >> @intCast(tb));
        if (a % fv.rest == 0) {
            const fa = fivesUpTo_128(a, 0, fv.count);
            const j = @max(tb - @as(i64, @ctz(a)), fv.count - fa, 0);
            if (j <= 19) {
                const pr = mul64(a, tte.p10lo(j));
                if (pr.hi == 0) {
                    const e = exp - j;
                    if ((e >= -6176) and (e <= 6111)) {
                        return D128.new(@bitCast(pr.lo / b), (e << 50) | signBit);
                    }
                }
            }
        }
    }

    // The dividend scaled by 10^k, three words, with k such that the quotient has 34
    // digits: lt is 1 when the dividend's leading digits are below the divisor's once
    // both are aligned.
    var n0: u64 = undefined;
    var n1: u64 = undefined;
    var n2: u64 = undefined;
    var k: i64 = undefined;
    if (xhi == 0) {
        // One-word dividend: whichever coefficient is shorter is scaled by the
        // difference in digits, the other by 10^0.
        const e = db - digitLen_word(a);
        const ea = @max(e, 0);
        const eb = @max(-e, 0);
        const am = mul64(a, tte.p10lo(ea));
        const bm = mul64(b, tte.p10lo(eb));
        const lt0 = sub64(am.lo, bm.lo, 0);
        const lt = sub64(am.hi, bm.hi, lt0.c).c;
        k = 33 + e + @as(i64, @intCast(lt));
        var m = a;
        var p = k;
        if (k > 38) {
            // Past the last 128-bit power: a has at most digits(b) - 4 digits then, and
            // a * 10^(k - 38) fits one word.
            m = a *% tte.p10lo(k - 38);
            p = 38;
        }
        const lo = mul64(m, tte.p10lo(p));
        const hi = mul64(m, tte.p10hi(p));
        const s1 = add64(lo.hi, hi.lo, 0);
        n0 = lo.lo;
        n1 = s1.v;
        n2 = hi.hi +% s1.c;
    } else {
        // Two-word dividend: it is the longer by e >= 0 digits, and the divisor scaled
        // by 10^e still fits two words.
        const e = calc.digitLen_int_128(@bitCast(a), @bitCast(xhi)) - db;
        const bm = mul64(b, tte.p10lo(e));
        const bh = bm.hi +% b *% tte.p10hi(e);
        const lt0 = sub64(a, bm.lo, 0);
        const lt = sub64(xhi, bh, lt0.c).c;
        k = 33 - e + @as(i64, @intCast(lt));
        const t0 = tte.p10lo(k);
        const t1 = tte.p10hi(k);
        const m00 = mul64(a, t0);
        const m01 = mul64(a, t1);
        const m10 = mul64(xhi, t0);
        const s1a = add64(m00.hi, m01.lo, 0);
        const s1b = add64(s1a.v, m10.lo, 0);
        n0 = m00.lo;
        n1 = s1b.v;
        n2 = m01.hi +% m10.hi +% xhi *% t1 +% s1a.c +% s1b.c;
    }
    const half = b >> 1;
    const c0 = add64(n0, half, 0);
    const c1 = add64(n1, 0, c0.c);
    n0 = c0.v;
    n1 = c1.v;
    n2 +%= c1.c;

    // The quotient is below 2^113, so n2 < b: each step's quotient is one word.
    var q1: u64 = undefined;
    var q0: u64 = undefined;
    var rem: u64 = undefined;
    if ((b >> 32) == 0) {
        // 32 bits at a time: each partial dividend is below b * 2^32.
        var w = (n2 << 32) | (n1 >> 32);
        var qa = w / b;
        w = ((w - qa * b) << 32) | (n1 & 0xFFFF_FFFF);
        var qb = w / b;
        w = ((w - qb * b) << 32) | (n0 >> 32);
        q1 = (qa << 32) | qb;
        qa = w / b;
        w = ((w - qa * b) << 32) | (n0 & 0xFFFF_FFFF);
        qb = w / b;
        q0 = (qa << 32) | qb;
        rem = w - qb * b;
    } else {
        const s: i64 = @clz(b);
        const dn = tte.shl64(b, s);
        const v = mg.vReciprocal_64_64_mgNewton(dn);
        const nh = tte.shl64(n2, s) | tte.shr64(n1, 64 - s);
        const nl = tte.shl64(n1, s) | tte.shr64(n0, 64 - s);
        const st = mg.divRem_q64r64_128x64x64_v_mg(@bitCast(nh), @bitCast(nl), @bitCast(dn), @bitCast(v));
        q1 = @bitCast(st.quotDw0);
        const st2 = mg.divRem_q64r64_128x64x64_v_mg(st.remDw0, @bitCast(tte.shl64(n0, s)), @bitCast(dn), @bitCast(v));
        q0 = @bitCast(st2.quotDw0);
        rem = tte.shr64(@bitCast(st2.remDw0), s);
    }

    var e = exp - k;
    if (rem == half) {
        // Exact: the zeros the scale put in go, as far as the preferred exponent.
        // q * b = x * 10^k, so q has k - j trailing zeros to strip, with j the least
        // power for which b divides x * 10^j (see the one-word test above): one exact
        // division by 10^(k - j).
        const tb: i64 = @ctz(b);
        const fb = fives_64(b >> @intCast(tb)).count;
        var tx: i64 = @ctz(a);
        if (a == 0) {
            tx = 64 + @as(i64, @ctz(xhi));
        }
        const j = @max(tb - tx, fb - fivesUpTo_128(a, xhi, fb), 0);
        const qq = divExactPow10_128(q0, q1, k - j);
        q0 = qq.lo;
        q1 = qq.hi;
        e = exp - j;
    } else if ((rem == 0) and ((b & 1) == 0)) {
        q0 &= ~@as(u64, 1); // a tie: the even neighbour
    }
    if (((q1 == tte.p10hi(34)) and (q0 == tte.p10lo(34))) or (e < -6176) or (e > 6111)) {
        return d128_divide_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
    }
    return D128.new(@bitCast(q0), (e << 50) | signBit | @as(i64, @bitCast(q1)));
}

/// divideSlow_tte is what d128_divide_tte's one-word path does not take. A two-word
/// divisor (20 to 34 digits) with finite nonzero operands has the same scale, bias and
/// reading of the remainder as the one-word path, with the division as two
/// Moller-Granlund 3-by-2 steps (Alg. 5). Everything else goes to
/// d128_divide_rnd_ctxnull. It is a function of its own, reached from the one-word
/// path's fallback, as in every port (in Go the other placements slowed the one-word
/// bands).
noinline fn divideSlow_tte(x: D128, y: D128) D128 {
    const a: u64 = @bitCast(x.ubdLo64);
    const xhi: u64 = @bitCast(d.d128_hi49(x));
    const b: u64 = @bitCast(y.ubdLo64);
    const yhi: u64 = @bitCast(d.d128_hi49(y));
    if (!d.bothFinite(x, y) or (yhi == 0) or ((a | xhi) == 0)) {
        return d128_divide_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
    }
    const signBit = (x.ubdHi64 ^ y.ubdHi64) & (1 << 49);
    const exp = d.d128_qExp(x) - d.d128_qExp(y);
    const dx = tte.digitLen_u128(a, xhi);
    const dy = tte.digitLen_u128(b, yhi);
    // lt is 1 when x's leading digits are below y's once aligned: the shorter
    // coefficient is scaled by the difference, the other by 10^0.
    const e = dy - dx;
    const ex = @max(e, 0);
    const ey = @max(-e, 0);
    const xm = mul64(a, tte.p10lo(ex));
    const xh = xm.hi +% a *% tte.p10hi(ex) +% xhi *% tte.p10lo(ex);
    const ym = mul64(b, tte.p10lo(ey));
    const yh = ym.hi +% b *% tte.p10hi(ey) +% yhi *% tte.p10lo(ey);
    const lt0 = sub64(xm.lo, ym.lo, 0);
    const lt = sub64(xh, yh, lt0.c).c;
    const k = 33 + e + @as(i64, @intCast(lt));

    // n = x * 10^k, four words. Past the last 128-bit power, x takes the excess first:
    // it has at most dy - 4 digits then, so the product still fits two words.
    var ml = a;
    var mh = xhi;
    var kt = k;
    if (k > 38) {
        const mm = mul64(a, tte.p10lo(k - 38));
        mh = mm.hi +% a *% tte.p10hi(k - 38) +% xhi *% tte.p10lo(k - 38);
        ml = mm.lo;
        kt = 38;
    }
    const t0 = tte.p10lo(kt);
    const t1 = tte.p10hi(kt);
    const m00 = mul64(ml, t0);
    const m01 = mul64(ml, t1);
    const m10 = mul64(mh, t0);
    const m11 = mul64(mh, t1);
    const s1a = add64(m00.hi, m01.lo, 0);
    const s1b = add64(s1a.v, m10.lo, 0);
    const s2a = add64(m01.hi, m10.hi, s1a.c);
    const s2b = add64(s2a.v, m11.lo, s1b.c);
    var n0 = m00.lo;
    var n1 = s1b.v;
    var n2 = s2b.v;
    var n3 = m11.hi +% s2a.c +% s2b.c;

    // Biased by half the divisor.
    const hl = (b >> 1) | (yhi << 63);
    const hh = yhi >> 1;
    const c0 = add64(n0, hl, 0);
    const c1 = add64(n1, hh, c0.c);
    const c2 = add64(n2, 0, c1.c);
    n0 = c0.v;
    n1 = c1.v;
    n2 = c2.v;
    n3 +%= c2.c;

    // Normalized: the divisor's top bit set (s >= 15, since yhi < 2^49), the dividend
    // shifted with it. The quotient is below 2^113, so the first step's quotient word
    // is below 2^49 and its precondition (n2:n1) < (v1:v0) holds.
    const s: i64 = @clz(yhi);
    const rs = 64 - s;
    const v1 = tte.shl64(yhi, s) | tte.shr64(b, rs);
    const v0 = tte.shl64(b, s);
    const vv = mg.vReciprocal_64_128_mgNewton(v1, v0);
    const st = mg.divRem_q64r128_192x128x64_v_mg(
        @bitCast(tte.shl64(n3, s) | tte.shr64(n2, rs)),
        @bitCast(tte.shl64(n2, s) | tte.shr64(n1, rs)),
        @bitCast(tte.shl64(n1, s) | tte.shr64(n0, rs)),
        @bitCast(v1),
        @bitCast(v0),
        @bitCast(vv),
    );
    var q1: u64 = @bitCast(st.quotDw0);
    const st2 = mg.divRem_q64r128_192x128x64_v_mg(st.remDw1, st.remDw0, @bitCast(tte.shl64(n0, s)), @bitCast(v1), @bitCast(v0), @bitCast(vv));
    var q0: u64 = @bitCast(st2.quotDw0);
    const r0: u64 = @bitCast(st2.remDw0);
    const r1: u64 = @bitCast(st2.remDw1);
    const remLo = tte.shr64(r0, s) | tte.shl64(r1, rs);
    const remHi = tte.shr64(r1, s);
    var e2 = exp - k;
    if ((remLo == hl) and (remHi == hh)) {
        // Exact: q * y = x * 10^k, so q has k - j trailing zeros to strip, j the least
        // power for which y divides x * 10^j.
        var ty: i64 = @ctz(b);
        if (b == 0) {
            ty = 64 + @as(i64, @ctz(yhi));
        }
        var tx: i64 = @ctz(a);
        if (a == 0) {
            tx = 64 + @as(i64, @ctz(xhi));
        }
        var yol = tte.shr64(b, ty & 63) | tte.shl64(yhi, 64 - (ty & 63));
        var yoh = tte.shr64(yhi, ty & 63);
        if (ty >= 64) {
            yol = tte.shr64(yhi, ty - 64);
            yoh = 0;
        }
        const fy = fivesUpTo_128(yol, yoh, 64);
        const j = @max(ty - tx, fy - fivesUpTo_128(a, xhi, fy), 0);
        const qq = divExactPow10_128(q0, q1, k - j);
        q0 = qq.lo;
        q1 = qq.hi;
        e2 = exp - j;
    } else if (((remLo | remHi) == 0) and ((b & 1) == 0)) {
        q0 &= ~@as(u64, 1); // a tie: the even neighbour
    }
    if (((q1 == tte.p10hi(34)) and (q0 == tte.p10lo(34))) or (e2 < -6176) or (e2 > 6111)) {
        return d128_divide_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
    }
    return D128.new(@bitCast(q0), (e2 << 50) | signBit | @as(i64, @bitCast(q1)));
}

/// digitLen_word is the number of decimal digits of c (0 for 0): the estimate from the
/// bit length is the count or one short, and it is short exactly when c - 10^t does
/// not borrow.
inline fn digitLen_word(c: u64) i64 {
    const t = (tte.bitLen_u64(c) * 1233) >> 12;
    return t + 1 - @as(i64, @intCast(sub64(c, tte.p10lo(t), 0).c));
}

const Fives = struct { count: i64, rest: u64 };

/// fives_64 returns how many times 5 divides n (n != 0) and n without those factors. n
/// is a multiple of 5 exactly when n times the inverse of 5 modulo 2^64 is at most
/// floor((2^64 - 1) / 5), and that product is then n / 5.
inline fn fives_64(n_in: u64) Fives {
    var n = n_in;
    var c: i64 = 0;
    while (true) {
        const m = n *% 0xCCCC_CCCC_CCCC_CCCD;
        if (m > 0x3333_3333_3333_3333) {
            return .{ .count = c, .rest = n };
        }
        n = m;
        c += 1;
    }
}

/// fivesUpTo_128 returns how many times 5 divides (hi:lo), which is not zero, up to
/// limit: the 128-bit form of fives_64's test.
inline fn fivesUpTo_128(lo_in: u64, hi_in: u64, limit: i64) i64 {
    var lo = lo_in;
    var hi = hi_in;
    var c: i64 = 0;
    while (c < limit) {
        // m = (hi:lo) * (2^128 inverse of 5), modulo 2^128.
        const mm = mul64(lo, 0xCCCC_CCCC_CCCC_CCCD);
        const mh = mm.hi +% lo *% 0xCCCC_CCCC_CCCC_CCCC +% hi *% 0xCCCC_CCCC_CCCC_CCCD;
        if ((mh > 0x3333_3333_3333_3333) or ((mh == 0x3333_3333_3333_3333) and (mm.lo > 0x3333_3333_3333_3333))) {
            return c;
        }
        lo = mm.lo;
        hi = mh;
        c += 1;
    }
    return c;
}

/// INV5POW_128[(s<<1)+0..1] is the inverse of 5^s modulo 2^128, lo/hi dwords, for s in
/// [0, 34]; the rest is padding for the index mask.
const INV5POW_128 = [128]i64{
    1,                    0,                    -3689348814741910323, -3689348814741910324,
    -8116567392432202711, 2951479051793528258,  2066035336255469781,  7968993439842526298,
    -3276141747490816367, 5283147502710415582,  6723469279985657373,  -2632719314199827207,
    8723391485480952121,  -4215892677581875765, -1944670517645719899, -4532527350258285477,
    -4078282918271054303, -906505470051657096,  -8194354213138031507, -7559998723494152066,
    5739826786856214345,  5866697884784990233,  1147965357371242869,  8552037206440818693,
    3918941886216158897,  -5668290188195656908, -6594909252240588867, 2555690777102778941,
    6059715779035702873,  511138155420555788,   8590640785290961221,  -3587121183657799166,
    -1971220657683718079, -717424236731559834,  -4083592946278653939, 7235212782137508679,
    -4506067403997641111, -2242306258314408588, 2788135333942382101,  -7827158881146702364,
    -3131721747953433903, -8944129405713161120, -8005041979074507427, 5589871748341188422,
    5777689233668919161,  -2571374465073672639, -2533810968008126491, -7892972522498555175,
    3182586621140285025,  -1578594504499711035, 636517324228057005,   -315718900899942207,
    127303464845611401,   7315553849303832205,  -3663888121772788043, -2226238044881143883,
    -8111475253838378255, -445247608976228777,  -1622295050767675651, 3600299292946664567,
    3364889804588375193,  -6658637770894487733, 8051675590401495685,  -1331727554178897547,
    1610335118080299137,  7112352118648041137,  -7056630605867760819, 5111819238471518550,
    -5100674935915462487, -6356333781789516937, 0,                    0,
    0,                    0,                    0,                    0,
    0,                    0,                    0,                    0,
    0,                    0,                    0,                    0,
    0,                    0,                    0,                    0,
    0,                    0,                    0,                    0,
    0,                    0,                    0,                    0,
    0,                    0,                    0,                    0,
    0,                    0,                    0,                    0,
    0,                    0,                    0,                    0,
    0,                    0,                    0,                    0,
    0,                    0,                    0,                    0,
    0,                    0,                    0,                    0,
    0,                    0,                    0,                    0,
    0,                    0,                    0,                    0,
};

const LoHi = struct { lo: u64, hi: u64 };

/// divExactPow10_128 returns (hi:lo) / 10^s for a quotient known to be exact, s in
/// [0, 34]: the factor 2^s is a shift, and the factor 5^s a multiply by its inverse
/// modulo 2^128.
inline fn divExactPow10_128(lo_in: u64, hi_in: u64, s: i64) LoHi {
    const lo = tte.shr64(lo_in, s) | tte.shl64(hi_in, 64 - s);
    const hi = tte.shr64(hi_in, s);
    const inv0: u64 = @bitCast(INV5POW_128[@intCast((s << 1) & 127)]);
    const inv1: u64 = @bitCast(INV5POW_128[@intCast(((s << 1) | 1) & 127)]);
    const qm = mul64(lo, inv0);
    return .{ .lo = qm.lo, .hi = qm.hi +% lo *% inv1 +% hi *% inv0 };
}
pub fn d128_divide_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_divide_rnd_ctxnull(x, y, rnd, null);
}
pub fn d128_divide_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_divide_rnd_ctxnull(x, y, ctx.round, ctx);
}

// MARK: - divideInteger

/// divideInteger never rounds -- `trunc(x/y)` is exact (or NaN/Inf), so there
/// is no `_rnd`/`_tte` rung. `_ctxnull` is the general body; `_ctx` forwards
/// with a flag sink, and the bare form forwards with none. Mirrors remainder.
pub fn d128_divideInteger(x: D128, y: D128) D128 {
    return d128_divideInteger_ctxnull(x, y, null);
}
pub fn d128_divideInteger_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_divideInteger_ctxnull(x, y, ctx);
}

pub fn d128_divide_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_divide_rnd_ctxnull(x, y, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    const resultSign = d.d128_signFlag(x) != d.d128_signFlag(y);
    if (d.bothFinite(x, y)) {
        if (d.d128_isNotZER(x) and d.d128_isNotZER(y)) {
            return divFnzFnz_rnd_ctx(x, y, resultSign, rounding, ctxnull);
        }
        if (d.d128_isZER(x) and d.d128_isZER(y)) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_ZERO_BY_ZERO, d.D128_QNAN0);
        }
        if (d.d128_isZER(x)) {
            return d.d128_zero(resultSign, d.d128_qExp(x) - d.d128_qExp(y));
        }
        return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, resultSign);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    verify(d.d128_isINF(x) or d.d128_isINF(y), "");
    if (d.d128_isINF(x) and d.d128_isINF(y)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_INF_BY_INF, d.D128_QNAN0);
    }
    if (d.d128_isINF(y)) {
        return d.d128_zero(resultSign, -6176);
    }
    return d.d128_infinity(resultSign);
}

pub fn d128_remainderTrunc(x: D128, y: D128) D128 {
    return d128_remainderTrunc_ctxnull(x, y, null);
}

pub fn d128_remainderTrunc_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_remainderTrunc_ctxnull(x, y, ctx);
}

pub fn d128_remainderTrunc_ctxnull(x: D128, y: D128, ctxnull: ?*Context) D128 {
    if (d.bothFinite(x, y)) {
        if (d.d128_isNotZER(x) and d.d128_isNotZER(y)) {
            return remainderTruncFnzFnz(x, y);
        }
        if (d.d128_isZER(x) and d.d128_isNotZER(y)) {
            return d.d128_zero(d.d128_signFlag(x), imin(d.d128_qExp(x), d.d128_qExp(y)));
        }
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_BY_ZERO_IN_REMAINDER_OP, d.D128_QNAN0);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    if (d.d128_isINF(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .INF_NUMERATOR_IN_REMAINDER_OP, d.D128_QNAN0);
    }
    return x;
}

pub fn d128_remainderNear(x: D128, y: D128) D128 {
    return d128_remainderNear_ctxnull(x, y, null);
}

pub fn d128_remainderNear_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_remainderNear_ctxnull(x, y, ctx);
}

pub fn d128_remainderNear_ctxnull(x: D128, y: D128, ctxnull: ?*Context) D128 {
    if (d.bothFinite(x, y)) {
        if (d.d128_isNotZER(x) and d.d128_isNotZER(y)) {
            return remainderNearFnzFnz(x, y);
        }
        if (d.d128_isZER(x) and d.d128_isNotZER(y)) {
            return d.d128_zero(d.d128_signFlag(x), imin(d.d128_qExp(x), d.d128_qExp(y)));
        }
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_BY_ZERO_IN_REMAINDER_OP, d.D128_QNAN0);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    if (d.d128_isINF(x)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .INF_NUMERATOR_IN_REMAINDER_OP, d.D128_QNAN0);
    }
    return x;
}

pub fn d128_divideInteger_ctxnull(x: D128, y: D128, ctxnull: ?*Context) D128 {
    if (d.bothFinite(x, y)) {
        if (d.d128_isNotZER(x) and d.d128_isNotZER(y)) {
            return divIntFnzFnz_rnd_ctx(x, y, ctxnull);
        }
        const resultSign = d.d128_signFlag(x) != d.d128_signFlag(y);
        if (d.d128_isZER(x) and d.d128_isZER(y)) {
            return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_ZERO_BY_ZERO, d.D128_QNAN0);
        }
        if (d.d128_isZER(x)) {
            return d.d128_zero(resultSign, 0);
        }
        return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, resultSign);
    }
    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    const resultSign = d.d128_signFlag(x) != d.d128_signFlag(y);
    verify(d.d128_isINF(x) or d.d128_isINF(y), "");
    if (d.d128_isINF(x) and d.d128_isINF(y)) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_INF_BY_INF, d.D128_QNAN0);
    }
    if (d.d128_isINF(x)) {
        return d.d128_infinity(resultSign);
    }
    return d.d128_zero(resultSign, 0);
}

fn divFnzFnz_rnd_ctx(x: D128, y: D128, resultSign: bool, rounding: Round, ctxnull: ?*Context) D128 {
    const m = d.d128_digitLen(y) - 1;
    const yCoeff = d.d128_u128(y);
    const qPreferred = d.d128_qExp(x) - d.d128_qExp(y);
    if ((yCoeff.dw0() == tables.pow10_128_dw0(m)) and (yCoeff.dw1() == tables.pow10_128_dw1(m))) {
        return divPow10Divisor_rnd_ctx(x, resultSign, qPreferred, m, rounding, ctxnull);
    }

    // CD-width divisor (digitLen(y) <= 4, so m <= 3). Two sub-paths:
    //   (a) integer-exact: xCoeff / yCoeff has remainder 0, so qI already sits at the preferred
    //       exponent as the canonical cohort member -- return it directly, no scale and
    //       no trailing-zero strip. This is the ET band: one 128/64 divide.
    //   (b) inexact: the scaled dividend is exactly 34 + digitLen(y) <= 38 digits, so it
    //       fits 128 bits, and the divisor fits 64 bits -- the whole correctly-rounded
    //       result is a single 128/64 on the scaled numerator. This is the WD/XD
    //       scaled-numerator path (below) narrowed to 128-bit width; it stays 128 bits
    //       throughout rather than widening the dividend to 256 for a full-width divide.
    if (m <= 3) {
        const xCoeff = d.d128_u128(x);
        const qint = divRem_q128r64_128x64(xCoeff.dw0(), xCoeff.dw1(), yCoeff.dw0());
        if ((qint.remDw0 == 0) and !arith.isZero_bool_128(qint.quotDw0, qint.quotDw1)) {
            return finalize.finalize_128_ctxnull(resultSign, qPreferred, arith.fromLoHi_128_64x64(qint.quotDw0, qint.quotDw1), residue.RESIDUE_EXACT, rounding, ctxnull);
        }
        const digitLenDeltaCD = d.d128_digitLen(x) - (m + 1);
        const numeratorScaleCD = 34 - digitLenDeltaCD;
        verify(numeratorScaleCD > 0, "");
        const scaledNumCD = mulPow10_128_128(x.ubdLo64, d.d128_hi49(x), numeratorScaleCD);
        const qr = divRem_q128r64_128x64(scaledNumCD.dw0(), scaledNumCD.dw1(), yCoeff.dw0());
        const residueCD = residue.residueFromRemainderDivisor_64(qr.remDw0, yCoeff.dw0());
        var qZcd = qPreferred - numeratorScaleCD;
        var coefficientCD = arith.fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1);
        if ((residueCD == residue.RESIDUE_EXACT) and (qZcd < qPreferred)) {
            const ss = strip_s128sc_128(coefficientCD.dw0(), coefficientCD.dw1(), qPreferred - qZcd);
            coefficientCD = arith.fromLoHi_128_64x64(ss.strippedDw0, ss.strippedDw1);
            qZcd += ss.stripCount;
        }
        return finalize.finalize_128_ctxnull(resultSign, qZcd, coefficientCD, residueCD, rounding, ctxnull);
    }

    const digitLenDelta = d.d128_digitLen(x) - (m + 1);
    const numeratorScale = 34 - digitLenDelta;
    verify(numeratorScale > 0, "");

    const scaledNumerator = mul_pow10.mulPow10_256_128(x.ubdLo64, d.d128_hi49(x), numeratorScale);
    const qr = u256DivResidue_128(scaledNumerator, yCoeff);
    var qZ = qPreferred - numeratorScale;
    var coefficient = arith.fromLoHi_128_64x64(qr.quotDw0, qr.quotDw1);

    if ((qr.residue == residue.RESIDUE_EXACT) and (qZ < qPreferred)) {
        const ss = strip_s128sc_128(coefficient.dw0(), coefficient.dw1(), qPreferred - qZ);
        coefficient = arith.fromLoHi_128_64x64(ss.strippedDw0, ss.strippedDw1);
        qZ += ss.stripCount;
    }

    return finalize.finalize_128_ctxnull(resultSign, qZ, coefficient, qr.residue, rounding, ctxnull);
}

// PT fast path: divide by a power of ten (value 10^(m + qExp(y))).
// The result is exact and keeps the dividend's coefficient: `Cx * 10^(qPreferred - m)`,
// where `qPreferred = qExp(x) - qExp(y)`. As in the general exact case, the natural
// exponent sits `m` below the preferred exponent, so strip up to `m` trailing zeros
// from `Cx` back toward it (no-op when `Cx` has none), then let `finalize` apply the
// usual range/clamp/subnormal handling. Never rounds.
fn divPow10Divisor_rnd_ctx(x: D128, resultSign: bool, qPreferred: i64, m: i64, rounding: Round, ctxnull: ?*Context) D128 {
    var qZ = qPreferred - m;
    var coefficient = d.d128_u128(x);
    if (m > 0) { // trailing zeros in Cx can move us back toward preferred
        const ss = strip_s128sc_128(coefficient.dw0(), coefficient.dw1(), m);
        coefficient = arith.fromLoHi_128_64x64(ss.strippedDw0, ss.strippedDw1);
        qZ += ss.stripCount;
    }
    return finalize.finalize_128_ctxnull(resultSign, qZ, coefficient, residue.RESIDUE_EXACT, rounding, ctxnull);
}

fn divIntFnzFnz_rnd_ctx(x: D128, y: D128, ctxnull: ?*Context) D128 {
    const q1 = d128_divide_rnd_ctxnull(x, y, Round.ROUND_TOWARD_ZERO, null); // quiet
    verify(d.d128_isFIN(q1), "");
    const q2 = toint.d128_roundToIntegralTowardZeroSignalInexact_ctxnull(q1, null);
    verify(d.d128_isFIN(q2), "");
    const q2Q = d.d128_qExp(q2);
    verify(q2Q >= 0, "");

    if (q2Q == 0) {
        return q2;
    }
    if (d.d128_isZER(q2)) {
        return d.d128_zero(d.d128_signFlag(q2), 0);
    }
    const zQ = q2Q;
    const digitLen = d.d128_digitLen(q2);
    const headroom = 34 - digitLen;
    if (headroom < zQ) {
        return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .DIV_INT_OVERFLOWS_COEFFICIENT, d.D128_QNAN0);
    }
    return d.decimalFNZ_128(d.d128_signFlag(q2), 0, mulPow10_128_128(q2.ubdLo64, d.d128_hi49(q2), zQ));
}

// MARK: - remainder

// RemainderExactWorkOrder.md §2. Both remainders are exact for every finite
// non-zero x and y, however large the quotient x/y (IEEE 754-2019 §5.3.1).
// Everything happens on coefficients at the common exponent
// e = min(qExp(x), qExp(y)):
//
//   X = |x|'s coefficient at e,  h = |y|'s coefficient at e,  r2 = X mod 2h
//
// r2 gives both the truncated remainder (r2 or r2 - h) and the parity of the
// truncated quotient (odd iff r2 >= h), which remainderNear needs for ties.
// When qExp(x) > qExp(y), X = xCoeff * 10^k is never formed: r2 = xCoeff * (10^k mod 2h)
// mod 2h. No quotient is ever formed, and the result's coefficient is below h
// (or below xCoeff when qExp(x) < qExp(y)), so it always fits 34 digits at e.
// Signs are applied last: the result takes the sign of x, or its negation
// when remainderNear rounds the quotient away from zero.

/// Whether qExp(x) < qExp(y) and the digit lengths alone show |y| > 2|x|:
/// both quotients are 0 and both remainders are x itself.
fn remQuotientIsZero(x: D128, y: D128) bool {
    const dd = d.d128_qExp(y) - d.d128_qExp(x);
    return (dd > 0) and (d.d128_digitLen(y) + dd > d.d128_digitLen(x) + 1);
}

/// h: |y|'s coefficient at e = min(qExp(x), qExp(y)). Below 10^35 once
/// remQuotientIsZero has been ruled out.
fn remDivisorAtMinExp(x: D128, y: D128) U128 {
    const dd = d.d128_qExp(y) - d.d128_qExp(x);
    if (dd <= 0) {
        return d.d128_u128(y);
    }
    verify(dd <= 34, "");
    return mulPow10_128_128(y.ubdLo64, d.d128_hi49(y), dd);
}

/// a mod m.
fn remMod(a: U128, m: U128) U128 {
    const qr = u256DivRem_128(U256.new(a.dw0(), a.dw1(), 0, 0), m);
    return arith.fromLoHi_128_64x64(qr.remDw0, qr.remDw1);
}

/// (a * b) mod m. The caller guarantees a * b / m < 2^128 (the u256DivRem_128
/// contract): here always a < 2^128 and b < m, or a, b < m.
fn remMulMod(a: U128, b: U128, m: U128) U128 {
    const p = mul_256_128x128(a.dw0(), a.dw1(), b.dw0(), b.dw1());
    const qr = u256DivRem_128(p, m);
    return arith.fromLoHi_128_64x64(qr.remDw0, qr.remDw1);
}

/// 10^k mod m, k in 1...12287, m >= 2. k <= 38 reads the table; larger k runs
/// left-to-right over 5-bit windows of k: acc <- acc^32 * 10^w mod m. Each
/// squaring has acc < m, and each window multiply has 10^w < 2^103, so every
/// quotient stays below 2^128.
fn remPow10Mod(k: i64, m: U128) U128 {
    if (k <= 38) {
        return remMod(tables.pow10U128(k), m);
    }
    var shift: i64 = 0;
    while ((k >> @intCast(shift)) > 31) {
        shift += 5;
    }
    var acc = remMod(tables.pow10U128(k >> @intCast(shift)), m);
    while (shift > 0) {
        shift -= 5;
        var i: i64 = 0;
        while (i < 5) {
            acc = remMulMod(acc, acc, m);
            i += 1;
        }
        const w = (k >> @intCast(shift)) & 31;
        if (w != 0) {
            acc = remMulMod(tables.pow10U128(w), acc, m);
        }
    }
    return acc;
}

/// r2 = X mod 2h, X = |x|'s coefficient at e = min(qExp(x), qExp(y)).
fn remCoeffMod2H(x: D128, y: D128, h: U128) U128 {
    const m = arith.shl_128_128(h.dw0(), h.dw1(), 1);
    const k = d.d128_qExp(x) - d.d128_qExp(y);
    if (k <= 0) {
        return remMod(d.d128_u128(x), m);
    }
    return remMulMod(d.d128_u128(x), remPow10Mod(k, m), m);
}

/// The finite result sign * r * 10^e; a zero r gives a zero of that sign.
fn remResult(sign: bool, e: i64, r: U128) D128 {
    if (arith.isZero_bool_128(r.dw0(), r.dw1())) {
        return d.d128_zero(sign, e);
    }
    return d.decimalFNZ_128(sign, e, r);
}

/// x - trunc(x/y) * y, exact.
fn remainderTruncFnzFnz(x: D128, y: D128) D128 {
    if (remQuotientIsZero(x, y)) {
        return x;
    }
    const h = remDivisorAtMinExp(x, y);
    const r2 = remCoeffMod2H(x, y, h);
    const e = imin(d.d128_qExp(x), d.d128_qExp(y));
    if (arith.cmp_int_128x128(r2.dw0(), r2.dw1(), h.dw0(), h.dw1()) >= 0) {
        return remResult(d.d128_signFlag(x), e, arith.sub_128_128x128(r2.dw0(), r2.dw1(), h.dw0(), h.dw1()));
    }
    return remResult(d.d128_signFlag(x), e, r2);
}

/// x - n * y, n = x/y rounded to the nearest integer, ties to even; exact.
fn remainderNearFnzFnz(x: D128, y: D128) D128 {
    if (remQuotientIsZero(x, y)) {
        return x;
    }
    const h = remDivisorAtMinExp(x, y);
    const r2 = remCoeffMod2H(x, y, h);
    const e = imin(d.d128_qExp(x), d.d128_qExp(y));
    const truncIsOdd = (arith.cmp_int_128x128(r2.dw0(), r2.dw1(), h.dw0(), h.dw1()) >= 0);
    const r = if (truncIsOdd) arith.sub_128_128x128(r2.dw0(), r2.dw1(), h.dw0(), h.dw1()) else r2;
    // Round the quotient away from zero when r > h/2, or r == h/2 and the
    // truncated quotient is odd: the remainder becomes -(h - r), 0 < h - r < h.
    const twoR = arith.shl_128_128(r.dw0(), r.dw1(), 1);
    const cmp = arith.cmp_int_128x128(twoR.dw0(), twoR.dw1(), h.dw0(), h.dw1());
    if ((cmp > 0) or ((cmp == 0) and truncIsOdd)) {
        return d.decimalFNZ_128(!d.d128_signFlag(x), e, arith.sub_128_128x128(h.dw0(), h.dw1(), r.dw0(), r.dw1()));
    }
    return remResult(d.d128_signFlag(x), e, r);
}
// Divide value/flags coverage — exact, power-of-ten divisor, non-terminating
// round-to-34, the inf/NaN/divByZero dispatch, and divideInteger / remainderTrunc
// / remainderNear — is exhaustively reconciled by the shared Rosetta corpus
// (dectest dqDivide / dqDivideInt / dqRemainder / dqRemainderNear + native
// divide / div1). No standalone tuples here.
