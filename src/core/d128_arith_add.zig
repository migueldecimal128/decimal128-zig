// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754 add. `d128_add_rnd_ctxnull` is the general body; the `_tte` (bare), `_rnd`,
//! and `_ctx` forms are thin specializations of it (rounding/ctx folded in). Its fast
//! entry returns directly, with no rounding and no flags, for the same sign, the same
//! exponent and coefficients that each fit in 64 bits; every other case tail-calls
//! the out-of-line `d128_add_slow_rnd_ctxnull`. Subtract reaches the shared
//! `addFnzFnz_rnd_ctxnull` for its aligned magnitude-add subcase.

const d = @import("d128.zig");
const D128 = d.D128;
const nc = @import("d128_non_computational.zig");
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const finalize = @import("finalize.zig");
const cmpMagFnzFnz = @import("d128_arith_compare.zig").cmpMagFnzFnz;
const div_pow10 = @import("div_pow10.zig");
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const tables = @import("../primitive/primitive_tables.zig");
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const arith = @import("../primitive/u128_arith.zig");
const addsub256 = @import("../primitive/u256_addsub.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const ushr_64_64 = @import("../primitive/tier0.zig").ushr_64_64;
const U128 = @import("../primitive/u128.zig").U128;
const verify = @import("../verify.zig").verify;
const sub = @import("d128_arith_sub.zig");
const tte = @import("finalize_tte.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");
const mul64 = tte.mul64;
const add64 = tte.add64;
const sub64 = tte.sub64;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}
inline fn imax(a: i64, b: i64) i64 {
    return if (a > b) a else b;
}

// MARK: - Add

/// The ties-to-even add without a context. One exponent and one sign, coefficients of
/// one word: the sum and its carry into x's high word, inline in the caller as Zig's
/// other fast entries are. Everything else goes to d128_add_slow_tte. Go writes both
/// into one frame (GoUbdKernelGapWorkOrder.md L4, L5). One result variable, one return
/// (see D128).
pub inline fn d128_add_tte(x: D128, y: D128) D128 {
    var z: D128 = undefined;
    if (((x.ubdHi64 ^ y.ubdHi64) | (x.ubdHi64 << 15)) == 0) {
        const r = add64(@bitCast(x.ubdLo64), @bitCast(y.ubdLo64), 0);
        z = D128.new(@bitCast(r.v), x.ubdHi64 + @as(i64, @intCast(r.c)));
    } else {
        z = d128_add_slow_tte(x, y);
    }
    return z;
}

/// The ties-to-even add past its first path: the word paths, in a frameless leaf (the
/// body is addSub_slow_tte; GoUbdKernelGapWorkOrder.md L4, L5). Everything else goes on
/// to d128_add_rest_tte.
pub noinline fn d128_add_slow_tte(x: D128, y: D128) callconv(.c) D128 {
    return addSub_slow_tte(x, y, false);
}

/// The ties-to-even add past its word paths, in one frame (the body is addSub_rest_tte).
pub noinline fn d128_add_rest_tte(x: D128, y: D128) callconv(.c) D128 {
    return addSub_rest_tte(x, y, false);
}

const ADDSUB_TTE_SIGN: i64 = 1 << 49;
const ADDSUB_TTE_HI49: u64 = (1 << 49) - 1;
const ADDSUB_TTE_EXP_MASK: i64 = ~((@as(i64, 1) << 50) - 1); // the qExp field of a high word

/// The ties-to-even add and subtract without a context past their inline first path
/// (GoUbdKernelGapWorkOrder.md L4, L5), in two bodies. addSub_slow_tte, the word paths,
/// is inlined into d128_add_slow_tte and d128_subtract_slow_tte; addSub_rest_tte,
/// everything past them, into d128_add_rest_tte and d128_subtract_rest_tte. Go writes the
/// body twice (its inliner stops at cost 80); Zig shares it. isSub flips y's sign
/// (x - y = x + (-y)) and picks the subtract entries; both callers pass a constant.
///
/// The word paths take two finite operands with one-word coefficients (their high words
/// hold no coefficient bits, which also excludes the specials): one exponent (a sum, or
/// a difference chosen by a select), or exponents at most 19 apart. There the operand
/// with the larger exponent is scaled by 10^gap, one 64x64 multiply, and the other
/// added or subtracted: no magnitude comparison and no digit count. The result is at
/// the smaller exponent, the preferred one, so it is exact; one that needs 35 digits or
/// more (it would round) goes on. An exact cancellation is +0, as rounding ties to even
/// gives.
///
/// Everything else is one tail call to d128_add_rest_tte or d128_subtract_rest_tte, a
/// frame of its own: the word paths need no callee-saved registers, so the slow entries
/// stay frameless leaves and do not pay the general body's register saves. On
/// same-exponent data the word paths are most of the slow-path traffic.
pub inline fn addSub_slow_tte(x: D128, y: D128, comptime isSub: bool) D128 {
    const xh = x.ubdHi64;
    const yh = if (isSub) (y.ubdHi64 ^ ADDSUB_TTE_SIGN) else y.ubdHi64;
    const xl: u64 = @bitCast(x.ubdLo64);
    const yl: u64 = @bitCast(y.ubdLo64);
    // One exponent and one sign with one-word coefficients (the sum and its carry) is
    // taken by the inline entry (d128_add_tte, d128_subtract_tte) before this.
    if ((@as(u64, @bitCast(xh | yh)) << 15) == 0) {
        // Both coefficients one word (which excludes the specials).
        if ((@as(u64, @bitCast(xh ^ yh)) >> 50) == 0) {
            // One exponent, opposite signs: the difference that did not borrow, chosen
            // by a select (either way about half the time). An exact zero is +0.
            const r = sub64(xl, yl, 0);
            var dv = r.v;
            if (r.c != 0) {
                dv = yl -% xl;
            }
            var sign = (xh ^ (@as(i64, @intCast(r.c)) << 49)) & ADDSUB_TTE_SIGN;
            if (dv == 0) {
                sign = 0;
            }
            return D128.new(@bitCast(dv), (xh & ~ADDSUB_TTE_SIGN) | sign);
        }
        // a has the larger exponent (the high words order by it), b the other, whose
        // exponent is the result's. Which one it is goes with the kind of data, so it is
        // a branch.
        const swap = xh < yh;
        const al = if (swap) yl else xl;
        const ah = if (swap) yh else xh;
        const bl = if (swap) xl else yl;
        const bh = if (swap) xh else yh;
        // A zero a with b not zero: the exact sum is b as it is, whose exponent is the
        // smaller, the preferred one (a zero line plus an amount, as in the tax
        // application). Tested here, where only the gap path pays for it. Two zeros go on
        // below: the difference gives +0 for opposite signs, and the sum keeps a shared sign.
        if ((al == 0) and (bl != 0)) {
            return D128.new(@bitCast(bl), bh);
        }
        const gap = (ah >> 50) - (bh >> 50);
        if (gap <= 19) {
            const pm = mul64(al, tte.p10lo(gap));
            var hi = pm.hi;
            var lo = pm.lo;
            var sign = ah & ADDSUB_TTE_SIGN;
            if (((ah ^ bh) & ADDSUB_TTE_SIGN) == 0) {
                const r = add64(lo, bl, 0);
                lo = r.v;
                hi +%= r.c;
            } else {
                // a * 10^gap - b is negative only when a * 10^gap is below 2^64: then
                // b's magnitude, the larger, less it, by a select.
                const r0 = sub64(lo, bl, 0);
                const r1 = sub64(hi, 0, r0.c);
                hi = r1.v;
                lo = r0.v;
                if (r1.c != 0) {
                    lo = 0 -% r0.v;
                    hi = 0;
                    sign ^= ADDSUB_TTE_SIGN;
                }
                if ((hi | lo) == 0) {
                    sign = 0; // an exact cancellation: +0
                }
            }
            // Below 10^34: the borrow of the subtraction.
            const bw0 = sub64(lo, tte.p10lo(34), 0);
            const bw = sub64(hi, tte.p10hi(34), bw0.c).c;
            if (bw != 0) {
                return D128.new(@bitCast(lo), (bh & ADDSUB_TTE_EXP_MASK) | sign | @as(i64, @bitCast(hi)));
            }
        }
    }
    if (isSub) {
        return sub.d128_subtract_rest_tte(x, y);
    }
    return d128_add_rest_tte(x, y);
}

/// The ties-to-even add and subtract past the word paths of addSub_slow_tte: one body,
/// inlined into d128_add_rest_tte and d128_subtract_rest_tte. isSub flips y's sign, as
/// there. First coefficients of up to two words at one exponent: the two-word sum, or
/// the two-word difference chosen by selects, which cannot reach 10^34. Then those whose
/// exponents are close enough that the scaled operand still has at most 34 digits: the
/// same arithmetic in two words, also exact. Then the rounding case (L5). Everything else
/// goes to the general slow entry, which gets y itself: a NaN y never reaches the paths
/// here (its high word holds coefficient bits), so subtract's flip of y's sign never
/// changes which NaN is returned.
pub inline fn addSub_rest_tte(x: D128, y: D128, comptime isSub: bool) D128 {
    const xh = x.ubdHi64;
    const yh = if (isSub) (y.ubdHi64 ^ ADDSUB_TTE_SIGN) else y.ubdHi64;
    const xl: u64 = @bitCast(x.ubdLo64);
    const yl: u64 = @bitCast(y.ubdLo64);
    slow: {
        if (!d.d128_bothFinite(x, y)) {
            break :slow;
        }
        // Coefficients of up to two words, exponents close enough that the one with the
        // larger exponent, scaled to the other's, still has at most 34 digits: the sum or
        // difference is exact at the smaller exponent, the preferred one, unless it
        // reaches 10^34.
        if ((@as(u64, @bitCast(xh ^ yh)) >> 49) == 0) {
            // One exponent and one sign: the two-word sum, exact below 10^34.
            const r = add64(xl, yl, 0);
            const hi = (@as(u64, @bitCast(xh)) & ADDSUB_TTE_HI49) + (@as(u64, @bitCast(yh)) & ADDSUB_TTE_HI49) + r.c;
            const bw0 = sub64(r.v, tte.p10lo(34), 0);
            const bw = sub64(hi, tte.p10hi(34), bw0.c).c;
            if (bw != 0) {
                return D128.new(@bitCast(r.v), (xh & ~@as(i64, ADDSUB_TTE_HI49)) | @as(i64, @bitCast(hi)));
            }
        } else if ((@as(u64, @bitCast(xh ^ yh)) >> 50) == 0) {
            // One exponent, opposite signs: the two-word difference that did not borrow,
            // chosen by selects. Its magnitude is at most the larger operand's, below
            // 10^34, so it is exact: no digit count and no 10^34 check. An exact zero is
            // +0.
            const d0 = sub64(xl, yl, 0);
            const d1 = sub64(@as(u64, @bitCast(xh)) & ADDSUB_TTE_HI49, @as(u64, @bitCast(yh)) & ADDSUB_TTE_HI49, d0.c);
            const m = 0 -% d1.c; // all ones when y's magnitude was the larger
            const n0 = sub64(0, d0.v, 0);
            const n1 = sub64(0, d1.v, n0.c);
            const lo = (d0.v & ~m) | (n0.v & m);
            const hi = (d1.v & ~m) | (n1.v & m);
            var sign = (xh ^ (@as(i64, @intCast(d1.c)) << 49)) & ADDSUB_TTE_SIGN;
            if ((hi | lo) == 0) {
                sign = 0; // an exact cancellation: +0
            }
            return D128.new(@bitCast(lo), (xh & ADDSUB_TTE_EXP_MASK) | sign | @as(i64, @bitCast(hi)));
        }
        const swap = xh < yh;
        const al = if (swap) yl else xl;
        const ah = if (swap) yh else xh;
        const bl = if (swap) xl else yl;
        const bh = if (swap) xh else yh;
        const a1 = @as(u64, @bitCast(ah)) & ADDSUB_TTE_HI49;
        const b1 = @as(u64, @bitCast(bh)) & ADDSUB_TTE_HI49;
        const gap = (ah >> 50) - (bh >> 50);
        var da: i64 = 0; // a's digits; a gap of 0 always fits, so it is not counted then
        if (gap != 0) {
            da = tte.digitLen_u128(al, a1);
        }
        if (gap <= 34 - da) {
            const t0 = tte.p10lo(gap);
            const t1 = tte.p10hi(gap);
            const pm = mul64(al, t0);
            var hi = pm.hi +% al *% t1 +% a1 *% t0;
            var lo = pm.lo;
            var sign = ah & ADDSUB_TTE_SIGN;
            if (((ah ^ bh) & ADDSUB_TTE_SIGN) == 0) {
                const r0 = add64(lo, bl, 0);
                const r1 = add64(hi, b1, r0.c);
                lo = r0.v;
                hi = r1.v;
            } else {
                const r0 = sub64(lo, bl, 0);
                const r1 = sub64(hi, b1, r0.c);
                // A borrow means b's magnitude was the larger: the negation and b's sign,
                // by selects (the borrow goes either way on aligned data).
                const n0 = sub64(0, r0.v, 0);
                const n1 = sub64(0, r1.v, n0.c);
                lo = if (r1.c != 0) n0.v else r0.v;
                hi = if (r1.c != 0) n1.v else r1.v;
                sign ^= @as(i64, @intCast(r1.c)) << 49;
                if ((hi | lo) == 0) {
                    sign = 0; // an exact cancellation: +0
                }
            }
            const bw0 = sub64(lo, tte.p10lo(34), 0);
            const bw = sub64(hi, tte.p10hi(34), bw0.c).c;
            if (bw != 0) {
                return D128.new(@bitCast(lo), (bh & ADDSUB_TTE_EXP_MASK) | sign | @as(i64, @bitCast(hi)));
            }
        } else if (da != 0) {
            // The result rounds (GoUbdKernelGapWorkOrder.md L5). a is scaled to 34 digits,
            // p = a * 10^m, and the result is p + or - b / 10^d at the exponent
            // exp = bExp + d. b / 10^d is rounded half up by adding half of 10^d first: q,
            // and the remainder rb of b + half, which is 0 exactly at a tie. Past d = 34,
            // b is below half a unit: q = 0 and it only says the result is inexact.
            const m = 34 - da;
            const dd = gap - m;
            var exp = (bh >> 50) + dd;
            const t0 = tte.p10lo(m);
            const t1 = tte.p10hi(m);
            const pm = mul64(al, t0);
            var sh = pm.hi +% al *% t1 +% a1 *% t0;
            var sl = pm.lo;
            var q0: u64 = 0;
            var q1: u64 = 0;
            var rb0: u64 = 1;
            var rb1: u64 = 0;
            var h0: u64 = 0;
            var h1: u64 = 0;
            if (dd <= 34) {
                const d0 = tte.p10lo(dd);
                const d1 = tte.p10hi(dd);
                h0 = (d0 >> 1) | (d1 << 63);
                h1 = d1 >> 1;
                const tl = add64(bl, h0, 0);
                const th = add64(b1, h1, tl.c);
                // (th:tl) / 10^d by the reciprocal (finalize_tte.zig).
                const qr = tte.divRemPow10_recip128(tl.v, th.v, dd);
                q0 = qr.q0;
                q1 = qr.q1;
                rb0 = qr.r0;
                rb1 = qr.r1;
            }
            const tie = (rb0 | rb1) == 0;
            const sign = ah & ADDSUB_TTE_SIGN; // p is the larger magnitude
            if (((ah ^ bh) & ADDSUB_TTE_SIGN) == 0) {
                const r = add64(sl, q0, 0);
                sl = r.v;
                sh = sh +% q1 +% r.c;
                const bw0 = sub64(sl, tte.p10lo(34), 0);
                const bw = sub64(sh, tte.p10hi(34), bw0.c).c;
                if (bw == 0) {
                    // 35 digits: round once more, at exp + 1, from the truncated sum (less
                    // the unit q's rounding added) and whether anything below it is
                    // nonzero.
                    const lt0 = sub64(rb0, h0, 0);
                    const lt = sub64(rb1, h1, lt0.c).c;
                    if ((dd <= 34) and (lt != 0)) {
                        const r1 = sub64(sl, 1, 0);
                        sl = r1.v;
                        sh -%= r1.c;
                    }
                    const sticky = (dd > 34) or (rb0 != h0) or (rb1 != h1);
                    const qr = tte.divRemPow10_recip128(sl, sh, 1);
                    sl = qr.q0;
                    sh = qr.q1;
                    const u = qr.r0;
                    if ((u > 5) or ((u == 5) and (sticky or ((sl & 1) != 0)))) {
                        const r2 = add64(sl, 1, 0);
                        sl = r2.v;
                        sh +%= r2.c;
                    }
                    exp += 1;
                } else if (tie) {
                    sl &= ~@as(u64, 1); // a tie: the even neighbour
                }
            } else {
                const r = sub64(sl, q0, 0);
                sl = r.v;
                sh = sh -% q1 -% r.c;
                if (tie) {
                    // p - b / 10^d lies halfway between s and s + 1: the even one.
                    const r1 = add64(sl, sl & 1, 0);
                    sl = r1.v;
                    sh +%= r1.c;
                }
                const bw0 = sub64(tte.p10lo(33), sl, 0);
                const bw = sub64(tte.p10hi(33), sh, bw0.c).c;
                if (bw == 0) {
                    // At most 10^33: a digit was lost to the scale. For d up to 4 the exact
                    // difference at bExp still fits two words; it is rounded to 34 digits
                    // from there.
                    if (dd > 4) {
                        break :slow;
                    }
                    const g0 = tte.p10lo(gap);
                    const g1 = tte.p10hi(gap);
                    const gm = mul64(al, g0);
                    const gh = gm.hi +% al *% g1 +% a1 *% g0;
                    const e0 = sub64(gm.lo, bl, 0);
                    const e1 = sub64(gh, b1, e0.c);
                    sl = e0.v;
                    sh = e1.v;
                    exp = bh >> 50;
                    const j = tte.digitLen_u128(sl, sh) - 34;
                    if (j > 0) {
                        const j0 = tte.p10lo(j);
                        const j1 = tte.p10hi(j);
                        const f0 = add64(sl, (j0 >> 1) | (j1 << 63), 0);
                        const fh = sh +% (j1 >> 1) +% f0.c;
                        const qr = tte.divRemPow10_recip128(f0.v, fh, j);
                        sl = qr.q0;
                        sh = qr.q1;
                        if ((qr.r0 | qr.r1) == 0) {
                            sl &= ~@as(u64, 1); // a tie: the even neighbour
                        }
                        exp += j;
                    }
                }
            }
            const bw0 = sub64(sl, tte.p10lo(34), 0);
            const bw = sub64(sh, tte.p10hi(34), bw0.c).c;
            if ((bw != 0) and (exp <= 6111)) {
                return D128.new(@bitCast(sl), (exp << 50) | sign | @as(i64, @bitCast(sh)));
            }
        }
    }
    if (isSub) {
        return sub.d128_subtract_slow_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
    }
    return d128_add_slow_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}
pub inline fn d128_add_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_add_rnd_ctxnull(x, y, rnd, null);
}
pub inline fn d128_add_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_add_rnd_ctxnull(x, y, ctx.round, ctx);
}

// Fast entry: same sign and exponent, and both coefficients below 2^64,
// returns directly (no rounding, no flags). Every other case tail-calls the
// out-of-line d128_add_slow_rnd_ctxnull.
pub inline fn d128_add_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    // The slow entry is noinline; this body is an inline fn, so it inlines via
    // _tte/_rnd/_ctx into the operator.
    // One test: (xHi ^ yHi) | xHi << 15 == 0 holds exactly when the high words
    // are equal (same qExp and sign) and hold no coefficient bits, which also
    // excludes the non-finite values (their coefficient bits are set).
    // One result variable, one return (see D128).
    var z: D128 = undefined;
    if (((x.ubdHi64 ^ y.ubdHi64) | (x.ubdHi64 << 15)) == 0) {
        // The sum is below 2^65, so canonical; its carry goes into x's high
        // word, whose qExp and sign carry through unchanged.
        const sum = arith.add_128_128x128(x.ubdLo64, x.ubdHi64, y.ubdLo64, 0);
        z = D128.new(sum.dw0(), sum.dw1());
    } else if (rounding.code == Round.ROUND_TIES_TO_EVEN.code and ctxnull == null) {
        // A caller whose rounding direction is a variable: ties to even without a
        // context takes d128_add_tte's word paths (its inline test is the one above).
        z = d128_add_slow_tte(x, y);
    } else if (rounding.code == Round.ROUND_05_UP.code) {
        // Checked here, not in the slow entry, so that entry stays as it was.
        z = d128_add05Up_ctxnull(x, y, ctxnull);
    } else {
        z = d128_add_slow_rnd_ctxnull(x, y, rounding, ctxnull);
    }
    return z;
}

// Slow entry: the non-finite, zero, and general finite-nonzero cases. Kept out
// of line so the fast entry stays small.
pub noinline fn d128_add_slow_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) callconv(.c) D128 {
    // Aligned operands whose coefficients sum below 2^112, ahead of the cold
    // ladder. hi49Sum fitting in 48 bits proves BOTH operands finite (nonfinite
    // coefficients are >= 10^34, whose bit 48 is set). The same sign adds the
    // two-word coefficients; otherwise the signs differ and the magnitudes
    // subtract. Both coefficients are canonical and unscaled, so the
    // difference is < 10^34 and packs raw; swapped means |x| < |y|, and the
    // result takes the larger magnitude's sign. Mirror of the subtract slow
    // entry's first test.
    const xHi49 = d.d128_hi49(x);
    const yHi49 = d.d128_hi49(y);
    const hi49Sum = xHi49 + yHi49;
    if ((ushr_64_64(hi49Sum, 48) == 0) and (d.d128_qExp(x) == d.d128_qExp(y))) {
        if (d.d128_qExpAndSignBit(x) == d.d128_qExpAndSignBit(y)) {
            // Same sign, coefficients of up to 112 bits: the two-word sum.
            // hi49Sum < 2^48, so the sum never carries into the qExp field and
            // x's qExp and sign carry through in its high word.
            const sum = arith.add_128_128x128(x.ubdLo64, x.ubdHi64, y.ubdLo64, yHi49);
            return D128.new(sum.dw0(), sum.dw1());
        }
        verify(d.d128_signFlag(x) != d.d128_signFlag(y), "");
        const ds = addsub256.subAbs_d128swap_128x128(x.ubdLo64, xHi49, y.ubdLo64, yHi49);
        if (arith.isZero_bool_128(ds.diffDw0, ds.diffDw1)) {
            return d.d128_zero(rounding.code == Round.ROUND_TOWARD_NEGATIVE.code, d.d128_qExp(x));
        }
        const resultQExpAndSignBit = d.d128_qExpAndSignBit(x) ^ @as(i64, if (ds.swap) 1 else 0);
        return D128.from_qexpsign_coeff(resultQExpAndSignBit, arith.fromLoHi_128_64x64(ds.diffDw0, ds.diffDw1));
    }
    if (d.d128_isNotFinite(x) or d.d128_isNotFinite(y)) {
        return addNonFinite_rnd_ctxnull(x, y, ctxnull);
    }
    if (d.d128_isZero(x)) {
        if (d.d128_isZero(y)) {
            const resultSign = (d.d128_signFlag(x) and d.d128_signFlag(y)) or ((d.d128_signFlag(x) != d.d128_signFlag(y)) and (rounding.code == Round.ROUND_TOWARD_NEGATIVE.code));
            return d.d128_zero(resultSign, imin(d.d128_qExp(x), d.d128_qExp(y)));
        }
        return preferMinimumQExp_exact(y, d.d128_qExp(x));
    }
    if (d.d128_isZero(y)) {
        return preferMinimumQExp_exact(x, d.d128_qExp(y));
    }
    return addFnzFnz_rnd_ctxnull(x, y, rounding, ctxnull);
}

// Finite-nonzero + finite-nonzero add core: nearly aligned operands are
// aligned exactly, the rest go to the unaligned kernels. Subtract delegates
// here through subtract(x, y) = add(x, negate(y)), so it is module-internal
// rather than file-private.
pub noinline fn addFnzFnz_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const qAligned = imin(d.d128_qExp(x), d.d128_qExp(y));
    const absXShift = d.d128_qExp(x) - qAligned; // one of these is zero
    const absYShift = d.d128_qExp(y) - qAligned;
    if (absXShift + absYShift <= 4) {
        // Exponents nearly aligned: align without overflowing 128 bits.
        const xCoeffAligned = if (absXShift == 0) d.d128_u128(x) else mulPow10_128_128(x.ubdLo64, d.d128_hi49(x), absXShift);
        const yCoeffAligned = if (absYShift == 0) d.d128_u128(y) else mulPow10_128_128(y.ubdLo64, d.d128_hi49(y), absYShift);

        var resultSign: bool = undefined;
        var resultCoeff: U128 = undefined;
        if (d.d128_signFlag(x) == d.d128_signFlag(y)) {
            resultSign = d.d128_signFlag(x);
            resultCoeff = arith.add_128_128x128(xCoeffAligned.dw0(), xCoeffAligned.dw1(), yCoeffAligned.dw0(), yCoeffAligned.dw1());
        } else {
            const ds = addsub256.subAbs_d128swap_128x128(xCoeffAligned.dw0(), xCoeffAligned.dw1(), yCoeffAligned.dw0(), yCoeffAligned.dw1());
            if (arith.isZero_bool_128(ds.diffDw0, ds.diffDw1)) {
                return d.d128_zero(rounding.code == Round.ROUND_TOWARD_NEGATIVE.code, qAligned);
            }
            resultSign = d.d128_signFlag(x) != ds.swap;
            resultCoeff = arith.fromLoHi_128_64x64(ds.diffDw0, ds.diffDw1);
        }
        if (tables.isLt_pow10_34_bool_128(resultCoeff.dw0(), resultCoeff.dw1())) {
            return D128.from_sign_qexp_coeff(resultSign, qAligned, resultCoeff);
        }
        return finalize.finalize_128_ctxnull(resultSign, qAligned, resultCoeff, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    if (d.d128_signFlag(x) == d.d128_signFlag(y)) {
        return addFnzFnzUnalignedLikeSign_rnd_ctxnull(x, y, rounding, ctxnull);
    } else {
        return addFnzFnzUnalignedUnlikeSign_rnd_ctxnull(x, y, rounding, ctxnull);
    }
}

// MARK: - Unaligned helpers

fn addFnzFnzUnalignedLikeSign_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const xQ = d.d128_qExp(x);
    const yQ = d.d128_qExp(y);
    verify(xQ != yQ, "");
    verify(d.d128_signFlag(x) == d.d128_signFlag(y), "");

    var m: D128 = undefined;
    var n: D128 = undefined;
    var mQ: i64 = undefined;
    var nQ: i64 = undefined;
    if (xQ > yQ) {
        m = x;
        n = y;
        mQ = xQ;
        nQ = yQ;
    } else {
        m = y;
        n = x;
        mQ = yQ;
        nQ = xQ;
    }
    const mDigitLen = d.d128_digitLen(m);
    const qDelta = mQ - nQ;
    verify(qDelta > 0, "");
    const headroom = 34 - mDigitLen;
    const shiftLeft = imin(imax(headroom, 0), qDelta);
    var zCoeff = if (shiftLeft == 0) d.d128_u128(m) else mulPow10_128_128(m.ubdLo64, d.d128_hi49(m), shiftLeft);
    const qAlign = mQ - shiftLeft;
    const shiftRight = qAlign - nQ;
    // MQ FAST TAIL: gap fully absorbed into m's headroom (shiftRight == 0), so n
    // already sits at the result scale and, being the same sign, its coefficient
    // simply adds. The sum is EXACT: skip the div-by-zero and residue finalize.
    if (shiftRight == 0) {
        const nCoeff = d.d128_u128(n);
        const sum = arith.add_128_128x128(zCoeff.dw0(), zCoeff.dw1(), nCoeff.dw0(), nCoeff.dw1());
        if (tables.isLt_pow10_34_bool_128(sum.dw0(), sum.dw1())) {
            return D128.from_sign_qexp_coeff(d.d128_signFlag(m), qAlign, sum);
        }
        return finalize.finalize_128_ctxnull(d.d128_signFlag(m), qAlign, sum, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    // Fully Swamped fast path: n lies strictly below the result's LSD.
    if ((shiftRight >= 35) or (shiftRight > d.d128_digitLen(n))) {
        return finalize.finalizeSwampedFnz_128_ctxnull(d.d128_signFlag(m), qAlign, zCoeff, residue.RESIDUE_LT_HALF, rounding, ctxnull);
    }
    const qr = div_pow10.div_128_pow10_checked_q128res(d.d128_u128(n), shiftRight);
    zCoeff = arith.add_128_128x128(zCoeff.dw0(), zCoeff.dw1(), qr.quotDw0, qr.quotDw1);
    return finalize.finalizeAddSubFnz_128_ctxnull(d.d128_signFlag(m), qAlign, zCoeff, qr.residue, rounding, ctxnull);
}

fn addFnzFnzUnalignedUnlikeSign_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    verify(d.d128_qExp(x) != d.d128_qExp(y), "");
    verify(d.d128_signFlag(x) != d.d128_signFlag(y), "");
    const cmp = cmpMagFnzFnz(x, y);
    if (cmp > 0) {
        return sub.subMagUnalignedFnzFnz_rnd_ctxnull(d.d128_signFlag(x), x, y, rounding, ctxnull);
    } else if (cmp < 0) {
        return sub.subMagUnalignedFnzFnz_rnd_ctxnull(d.d128_signFlag(y), y, x, rounding, ctxnull);
    } else {
        return d.d128_zero(rounding.code == Round.ROUND_TOWARD_NEGATIVE.code, imin(d.d128_qExp(x), d.d128_qExp(y)));
    }
}

fn addNonFinite_rnd_ctxnull(x: D128, y: D128, ctxnull: ?*Context) D128 {
    if (d.d128_isNaN(x) or d.d128_isNaN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    verify(d.d128_isInfinite(x) or d.d128_isInfinite(y), "");
    if (d.d128_isFinite(x)) {
        return y;
    }
    if (d.d128_isFinite(y)) {
        return x;
    }
    if (d.d128_signFlag(x) == d.d128_signFlag(y)) {
        return x;
    }
    return ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .MAGNITUDE_SUBTRACTION_OF_INFINITIES, d.D128_QNAN0);
}

// MARK: - Shared helpers

/// Lowers x's exponent toward otherExp by scaling its coefficient up into the
/// free digits, exactly (the value is unchanged). Returns x unchanged when
/// there is no headroom or otherExp >= qExp(x). Shared with fma.
pub fn preferMinimumQExp_exact(x: D128, otherExp: i64) D128 {
    const xSign = d.d128_signFlag(x);
    const xQ = d.d128_qExp(x);
    const xCoeff = d.d128_u128(x);
    const delta = xQ - otherExp;
    if (delta <= 0) {
        return x;
    }
    const headroom = imax(0, 34 - d.d128_digitLen(x));
    if (headroom == 0) {
        return x;
    }
    const expRoom = xQ + 6176;
    const shiftLeft = imin(imin(headroom, delta), expRoom);
    const zCoeff = if (shiftLeft == 0) xCoeff else mulPow10_128_128(xCoeff.dw0(), xCoeff.dw1(), shiftLeft);
    const zQ = xQ - shiftLeft;
    verify(finalize.isCanonical34_128(zQ, zCoeff), "");
    return D128.from_sign_qexp_coeff(xSign, zQ, zCoeff);
}

/// The round-05up route for add (round05_up.zig): toward zero, then fix the last
/// digit.
pub noinline fn d128_add05Up_ctxnull(x: D128, y: D128, ctxnull: ?*Context) callconv(.c) D128 {
    var local = Flags.new();
    var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
    const t = d128_add_slow_rnd_ctxnull(x, y, Round.ROUND_TOWARD_ZERO, &tz);
    return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
}

// MARK: - Tests

// Value/flags coverage for add/subtract (aligned, unaligned, swamped, and the
// non-finite dispatch) is exhaustively exercised by the shared Rosetta corpus
// (dectest dqAdd/dqSubtract + native add/subtract). No standalone tuples here.
