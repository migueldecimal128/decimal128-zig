// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754 subtract. Subtraction is add-with-negated-y after its own aligned fast
//! path: `d128_subtract_rnd_ctxnull` is the general body under the `_tte`, `_rnd` and
//! `_ctx` forms. The aligned magnitude-add subcase delegates to add's
//! `addFnzFnz_rnd_ctxnull`; the unaligned magnitude-subtract kernel
//! `subMagUnalignedFnzFnz_rnd_ctxnull` lives here, and add's unlike-sign path reaches it
//! too.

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
const add = @import("d128_arith_add.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}

// MARK: - Subtract

/// The ties-to-even subtract without a context: d128_add_tte with y's sign flipped
/// (x - y = x + (-y)). One exponent, opposite signs, coefficients of one word: the sum of
/// the magnitudes and its carry into x's high word, inline in the caller. Everything
/// else goes to d128_subtract_slow_tte (GoUbdKernelGapWorkOrder.md L4, L5). One result
/// variable, one return (see D128).
pub inline fn d128_subtract_tte(x: D128, y: D128) D128 {
    var z: D128 = undefined;
    if (((x.ubdHi64 ^ y.ubdHi64 ^ (@as(i64, 1) << 49)) | (x.ubdHi64 << 15)) == 0) {
        const lo = @as(u64, @bitCast(x.ubdLo64)) +% @as(u64, @bitCast(y.ubdLo64));
        const c: i64 = @intFromBool(lo < @as(u64, @bitCast(x.ubdLo64)));
        z = D128.new(@bitCast(lo), x.ubdHi64 + c);
    } else {
        z = d128_subtract_slow_tte(x, y);
    }
    return z;
}

/// The ties-to-even subtract past its first path: the word paths, in a frameless leaf
/// (add's body addSub_slow_tte with y's sign flipped). Everything else goes on to
/// d128_subtract_rest_tte.
pub noinline fn d128_subtract_slow_tte(x: D128, y: D128) callconv(.c) D128 {
    return add.addSub_slow_tte(x, y, true);
}

/// The ties-to-even subtract past its word paths, in one frame (add's body
/// addSub_rest_tte).
pub noinline fn d128_subtract_rest_tte(x: D128, y: D128) callconv(.c) D128 {
    return add.addSub_rest_tte(x, y, true);
}
pub inline fn d128_subtract_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_subtract_rnd_ctxnull(x, y, rnd, null);
}
pub inline fn d128_subtract_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_subtract_rnd_ctxnull(x, y, ctx.round, ctx);
}

// Fast entry: same sign and exponent, and both coefficients below 2^64 (an
// effective subtraction), returns directly unless the difference is zero. A
// zero difference, and every other case, tail-calls the out-of-line
// d128_subtract_slow_rnd_ctxnull.
pub inline fn d128_subtract_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    // The slow entry is noinline; this body is an inline fn, so it inlines via
    // _tte/_rnd/_ctx into the operator. Add's one-test guard: same qExp, same
    // sign, no coefficient bits in either high word.
    // One result variable, one return (see D128).
    var z: D128 = undefined;
    out: {
        if (((x.ubdHi64 ^ y.ubdHi64) | (x.ubdHi64 << 15)) == 0) {
            // The two-word difference's high dword is all ones exactly when the
            // low words borrow (|y| > |x|): it is the mask that negates the
            // difference and flips the sign. A zero difference goes to the slow
            // entry, since its sign depends on the rounding direction.
            const diff = arith.sub_128_128x128(x.ubdLo64, 0, y.ubdLo64, 0);
            if (diff.dw0() != 0) {
                const borrowMask = diff.dw1();
                z = D128.new((diff.dw0() ^ borrowMask) -% borrowMask, x.ubdHi64 ^ (borrowMask & (@as(i64, 1) << 49)));
                break :out;
            }
        }
        if (rounding.code == Round.ROUND_TIES_TO_EVEN.code and ctxnull == null) {
            // A caller whose rounding direction is a variable: ties to even without a
            // context takes d128_subtract_tte. Its inline test (one exponent, opposite
            // signs) is not the one above, and its word paths assume that test missed.
            z = d128_subtract_tte(x, y);
        } else if (rounding.code == Round.ROUND_05_UP.code) {
            // Checked here, not in the slow entry, so that entry stays as it was.
            z = d128_subtract05Up_ctxnull(x, y, ctxnull);
        } else {
            z = d128_subtract_slow_rnd_ctxnull(x, y, rounding, ctxnull);
        }
    }
    return z;
}

// Slow entry: NaN operands, then everything else the fast entry did not
// resolve, through add's non-finite, zero and finite-nonzero paths with y
// negated (subtract(x, y) = add(x, negate(y))).
pub noinline fn d128_subtract_slow_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) callconv(.c) D128 {
    // Aligned operands whose coefficients sum below 2^112, ahead of the cold
    // ladder. hi49Sum < 2^48 proves both operands finite (non-finite
    // coefficients are >= 10^34, whose bit 48 is set). Opposite signs add the
    // magnitudes; same signs subtract them unless the difference is zero.
    const xHi49 = d.d128_hi49(x);
    const yHi49 = d.d128_hi49(y);
    const hi49Sum = xHi49 + yHi49;
    if ((ushr_64_64(hi49Sum, 48) == 0) and (d.d128_qExp(x) == d.d128_qExp(y))) {
        if (d.d128_qExpAndSignBit(x) != d.d128_qExpAndSignBit(y)) {
            // Opposite signs: magnitude addition; x's qExp and sign carry through.
            const sum = arith.add_128_128x128(x.ubdLo64, x.ubdHi64, y.ubdLo64, yHi49);
            return D128.new(sum.dw0(), sum.dw1());
        }
        const ds = addsub256.subAbs_d128swap_128x128(x.ubdLo64, xHi49, y.ubdLo64, yHi49);
        if (!arith.isZero_bool_128(ds.diffDw0, ds.diffDw1)) {
            const resultQExpAndSignBit = d.d128_qExpAndSignBit(x) ^ @as(i64, if (ds.swap) 1 else 0);
            return D128.from_qexpsign_coeff(resultQExpAndSignBit, arith.fromLoHi_128_64x64(ds.diffDw0, ds.diffDw1));
        }
    }
    // The NaN, non-finite, zero and general cases.
    if (d.d128_isNaN(x) or d.d128_isNaN(y)) {
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }
    const yNeg = nc.d128_negate(y);
    if (d.d128_isNotFinite(x) or d.d128_isNotFinite(yNeg) or d.d128_isZero(x) or d.d128_isZero(yNeg)) {
        return add.d128_add_rnd_ctxnull(x, yNeg, rounding, ctxnull);
    }
    return add.addFnzFnz_rnd_ctxnull(x, yNeg, rounding, ctxnull);
}

// MARK: - Magnitude-subtract kernel (module-visible: add's unlike-sign path calls it)

pub fn subMagUnalignedFnzFnz_rnd_ctxnull(zSign: bool, m: D128, s: D128, rounding: Round, ctxnull: ?*Context) D128 {
    verify(d.d128_isFiniteNonzero(m) and d.d128_isFiniteNonzero(s), "");
    verify(d.d128_qExp(m) != d.d128_qExp(s), "");
    verify(cmpMagFnzFnz(m, s) > 0, "");
    const mQ = d.d128_qExp(m);
    const mCoeff = d.d128_u128(m);
    const mDigitLen = calc.digitLen_int_128(mCoeff.dw0(), mCoeff.dw1());
    const sQ = d.d128_qExp(s);
    const sCoeff = d.d128_u128(s);
    var sDigitLen: i64 = -1;
    const gap = mQ - sQ;
    if (gap < 0) {
        // |m| > |s| but qExp(m) < qExp(s): scale s up and subtract.
        const prod = mulPow10_128_128(sCoeff.dw0(), sCoeff.dw1(), -gap);
        const diff = arith.sub_128_128x128(mCoeff.dw0(), mCoeff.dw1(), prod.dw0(), prod.dw1());
        return finalize.finalize_128_ctxnull(zSign, mQ, diff, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    verify(mDigitLen <= 34, "");
    const headroom = 34 - mDigitLen;

    // MQ FAST TAIL (magnitude subtraction): gap fully absorbed into m's headroom
    // (gap <= headroom), so s already sits at the result scale and m*10^gap - s is
    // EXACT — no guard digit, no divide, no residue. diff < 10^34 because |m| > |s|
    // and m*10^gap has <= 34 digits; result exponent sQ is the preferred (minimum)
    // exponent for an exact subtraction.
    if (gap <= headroom) {
        const mScaled = mulPow10_128_128(mCoeff.dw0(), mCoeff.dw1(), gap);
        const diff = arith.sub_128_128x128(mScaled.dw0(), mScaled.dw1(), sCoeff.dw0(), sCoeff.dw1());
        if (tables.isLt_pow10_34_bool_128(diff.dw0(), diff.dw1())) {
            return D128.from_sign_qexp_coeff(zSign, sQ, diff);
        }
        return finalize.finalize_128_ctxnull(zSign, sQ, diff, residue.RESIDUE_EXACT, rounding, ctxnull);
    }

    // Fully + Borderline Swamped fast path, at 34-digit (headroom) scale.
    const shiftM34 = imin(gap, headroom);
    const qAlign34 = mQ - shiftM34;
    const shiftS34 = qAlign34 - sQ;
    var isSwamped = (shiftS34 >= 35);
    if (!isSwamped) {
        sDigitLen = calc.digitLen_int_128(sCoeff.dw0(), sCoeff.dw1());
        isSwamped = (shiftS34 >= sDigitLen);
    }
    if (isSwamped) {
        const mScaled = if (shiftM34 == 0) mCoeff else mulPow10_128_128(mCoeff.dw0(), mCoeff.dw1(), shiftM34);
        if (tables.cmp_int_128x128_pow10(mScaled.dw0(), mScaled.dw1(), 33) != 0) { // not 10^33
            var raw: Residue = undefined;
            if ((shiftS34 >= 35) or (shiftS34 > sDigitLen)) {
                raw = residue.RESIDUE_LT_HALF;
            } else {
                raw = residue.residueFromDecadeWithDigitLen_128(sCoeff.dw0(), sCoeff.dw1(), sDigitLen);
            }
            const z = arith.sub_128_128x128(mScaled.dw0(), mScaled.dw1(), 1, 0);
            return finalize.finalizeSwampedFnz_128_ctxnull(zSign, qAlign34, z, residue.residueSubtractionInverse(raw), rounding, ctxnull);
        }
        // mScaled == 10^33: fall through to the guard path.
    }

    // Power-of-ten swamped (the 10^33 exception) and partial overlap: keep the guard.
    const headroomWithGuard = 1 + headroom;
    const shiftMLeft = imin(gap, headroomWithGuard);

    const qAlign = mQ - shiftMLeft;
    const shiftSRight = qAlign - sQ;
    verify(shiftSRight >= 0, "");

    var zCoeff = mulPow10_128_128(mCoeff.dw0(), mCoeff.dw1(), shiftMLeft);
    if (sDigitLen == -1) {
        sDigitLen = calc.digitLen_int_128(sCoeff.dw0(), sCoeff.dw1());
    }
    // Fully Swamped fast path (at guard scale).
    if (shiftSRight > sDigitLen) {
        const z = arith.sub_128_128x128(zCoeff.dw0(), zCoeff.dw1(), 1, 0);
        return finalize.finalizeAddSubFnz_128_ctxnull(zSign, qAlign, z, residue.residueSubtractionInverse(residue.RESIDUE_LT_HALF), rounding, ctxnull);
    }
    const qr = div_pow10.div_128_pow10_checked_q128res(sCoeff, shiftSRight);
    const rawResidue = qr.residue;
    zCoeff = arith.sub_128_128x128(zCoeff.dw0(), zCoeff.dw1(), qr.quotDw0, qr.quotDw1);
    var res: Residue = undefined;
    if (rawResidue == residue.RESIDUE_EXACT) {
        res = residue.RESIDUE_EXACT;
    } else {
        res = residue.residueSubtractionInverse(rawResidue);
        zCoeff = arith.sub_128_128x128(zCoeff.dw0(), zCoeff.dw1(), 1, 0);
    }
    return finalize.finalizeAddSubFnz_128_ctxnull(zSign, qAlign, zCoeff, res, rounding, ctxnull);
}

/// The round-05up route for subtract (round05_up.zig): toward zero, then fix the last
/// digit.
pub noinline fn d128_subtract05Up_ctxnull(x: D128, y: D128, ctxnull: ?*Context) callconv(.c) D128 {
    var local = Flags.new();
    var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
    const t = d128_subtract_slow_rnd_ctxnull(x, y, Round.ROUND_TOWARD_ZERO, &tz);
    return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
}
