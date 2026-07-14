//! D38 add/subtract (round-half-even, no flags). Aligns operands by exponent,
//! folding the smaller operand's shifted-out digits into a residue, then routes
//! through d38_finalize_128/256.

const std = @import("std");
const d38mod = @import("d38.zig");
const D38 = d38mod.D38;
const d38_cmpMag = @import("d38_compare.zig").d38_cmpMag;
const d38fin = @import("d38_finalize.zig");
const U128 = @import("../primitive/u128.zig").U128;
const U256 = @import("../primitive/u256.zig").U256;
const arith = @import("../primitive/u128_arith.zig");
const addsub256 = @import("../primitive/u256_addsub.zig");
const mul_pow10 = @import("../primitive/mul_pow10.zig");
const tables = @import("../primitive/primitive_tables.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const div_pow10 = @import("div_pow10.zig");
const verify = @import("../verify.zig").verify;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}

fn d38_addAlignedLikeSign(x: D38, y: D38) D38 {
    const sum = arith.add_128_128x128(x.coeffLo64, x.coeffHi64, y.coeffLo64, y.coeffHi64);
    if (tables.cmp_int_128x128_pow10(sum.dw0(), sum.dw1(), 38) < 0) {
        return d38mod.d38_fromQExpAndSignBit_64x64(x.qExpAndSignBit, sum.dw0(), sum.dw1());
    }
    return d38fin.d38_finalize_128(d38mod.d38_signFlag(x), d38mod.d38_qExp(x), sum, residue.RESIDUE_EXACT);
}

fn d38_addAlignedUnlikeSign(x: D38, y: D38) D38 {
    verify(d38mod.d38_qExp(x) == d38mod.d38_qExp(y), "");
    verify(d38mod.d38_signFlag(x) != d38mod.d38_signFlag(y), "");
    const ds = arith.subAbs_d128swap_128x128(x.coeffLo64, x.coeffHi64, y.coeffLo64, y.coeffHi64);
    if (arith.isZero_bool_128(ds.diffDw0, ds.diffDw1)) {
        return d38mod.D38_ZERO;
    }
    // swapped means |x| < |y|: flip the sign.
    return d38mod.d38_fromQExpAndSignBit_64x64(x.qExpAndSignBit ^ @as(i32, if (ds.swap) 1 else 0), ds.diffDw0, ds.diffDw1);
}

fn d38_addUnalignedLikeSign(x: D38, y: D38) D38 {
    verify((d38mod.d38_digitLen(x) <= 38) and (d38mod.d38_digitLen(y) <= 38), "");
    verify(d38mod.d38_qExp(x) != d38mod.d38_qExp(y), "");
    verify(d38mod.d38_signFlag(x) == d38mod.d38_signFlag(y), "");

    var m: D38 = undefined;
    var n: D38 = undefined;
    if (d38mod.d38_qExp(x) > d38mod.d38_qExp(y)) {
        m = x;
        n = y;
    } else {
        m = y;
        n = x;
    }
    const mQ = d38mod.d38_qExp(m);
    const nQ = d38mod.d38_qExp(n);
    const mDigitLen = d38mod.d38_digitLen(m);
    const nDigitLen = d38mod.d38_digitLen(n);
    const qDelta = mQ - nQ;
    verify(qDelta > 0, "");
    const headroom = 38 - mDigitLen;
    const shiftLeft = imin(headroom, qDelta);
    var zU128 = mul_pow10.mulPow10_128_128(m.coeffLo64, m.coeffHi64, shiftLeft);
    const qAlign = mQ - shiftLeft;
    const shiftRight = qAlign - nQ;
    var res: Residue = undefined;
    if (shiftRight == 0) {
        verify(shiftLeft > 0, "");
        zU128 = arith.add_128_128x128(zU128.dw0(), zU128.dw1(), n.coeffLo64, n.coeffHi64);
        res = residue.RESIDUE_EXACT;
    } else if (shiftRight > nDigitLen) {
        res = if (d38mod.d38_isZero(n)) residue.RESIDUE_EXACT else residue.RESIDUE_LT_HALF;
    } else if (shiftRight == nDigitLen) {
        const nU128 = d38mod.d38_u128(n);
        res = residue.residueFromDecadeWithDigitLen_128(nU128.dw0(), nU128.dw1(), nDigitLen);
    } else {
        const qr = div_pow10.div_128_pow10_q128res(d38mod.d38_u128(n), shiftRight);
        res = qr.residue;
        zU128 = arith.add_128_128x128(zU128.dw0(), zU128.dw1(), qr.quotDw0, qr.quotDw1);
    }
    return d38fin.d38_finalize_128(d38mod.d38_signFlag(m), qAlign, zU128, res);
}

fn d38_subMagUnalignedFnzFnz(zSign: bool, m: D38, s: D38) D38 {
    verify(d38mod.d38_qExp(m) != d38mod.d38_qExp(s), "");
    verify(d38_cmpMag(m, s) > 0, "");
    const mQ = d38mod.d38_qExp(m);
    const mU128 = d38mod.d38_u128(m);
    const mDigitLen = calc.digitLen_int_128(mU128.dw0(), mU128.dw1());
    const sQ = d38mod.d38_qExp(s);
    const sU128 = d38mod.d38_u128(s);
    const sDigitLen = calc.digitLen_int_128(sU128.dw0(), sU128.dw1());
    const gap = mQ - sQ;

    if (gap < 0) {
        // |m| > |s| but qExp(m) < qExp(s): scale s up to m's qExp in U256.
        const sScaled = mul_pow10.mulPow10_256_128(sU128.dw0(), sU128.dw1(), -gap);
        const diff = addsub256.sub_256_256x256(mU128.dw0(), mU128.dw1(), 0, 0, sScaled.dw0(), sScaled.dw1(), sScaled.dw2(), sScaled.dw3());
        verify(arith.isZero_bool_128(diff.dw2(), diff.dw3()), "");
        verify(tables.cmp_int_128x128_pow10(diff.dw0(), diff.dw1(), 38) < 0, "");
        return d38mod.d38_fromSignQExp_64x64(zSign, mQ, diff.dw0(), diff.dw1());
    }

    verify(mDigitLen <= 38, "");
    verify(sDigitLen <= 38, "");
    const headroomWithGuard = 1 + 38 - mDigitLen;
    const shiftMLeft = imin(gap, headroomWithGuard);
    var zCoeff = mul_pow10.mulPow10_256_128(mU128.dw0(), mU128.dw1(), shiftMLeft);

    const qAlign = mQ - shiftMLeft;
    const shiftSRight = qAlign - sQ;
    verify(shiftSRight >= 0, "");

    var res: Residue = undefined;
    if (shiftSRight == 0) {
        zCoeff = addsub256.sub_256_256x256(zCoeff.dw0(), zCoeff.dw1(), zCoeff.dw2(), zCoeff.dw3(), sU128.dw0(), sU128.dw1(), 0, 0);
        res = residue.RESIDUE_EXACT;
    } else if (shiftSRight >= sDigitLen) {
        if (shiftSRight > sDigitLen) {
            res = residue.RESIDUE_GT_HALF;
        } else {
            res = residue.residueSubtractionInverse(residue.residueFromDecadeWithDigitLen_128(sU128.dw0(), sU128.dw1(), sDigitLen));
        }
        verify(res != residue.RESIDUE_EXACT, "");
        zCoeff = addsub256.sub_256_256x256(zCoeff.dw0(), zCoeff.dw1(), zCoeff.dw2(), zCoeff.dw3(), 1, 0, 0, 0);
    } else {
        const qr = div_pow10.div_128_pow10_q128res(sU128, shiftSRight);
        const residueT = qr.residue;
        zCoeff = addsub256.sub_256_256x256(zCoeff.dw0(), zCoeff.dw1(), zCoeff.dw2(), zCoeff.dw3(), qr.quotDw0, qr.quotDw1, 0, 0);
        res = residue.residueSubtractionInverse(residueT);
        if (residueT != residue.RESIDUE_EXACT) {
            zCoeff = addsub256.sub_256_256x256(zCoeff.dw0(), zCoeff.dw1(), zCoeff.dw2(), zCoeff.dw3(), 1, 0, 0, 0);
        }
    }
    return d38fin.d38_finalize_256(zSign, qAlign, zCoeff, res);
}

fn d38_addUnalignedUnlikeSign(x: D38, y: D38) D38 {
    verify(d38mod.d38_qExp(x) != d38mod.d38_qExp(y), "");
    verify(d38mod.d38_signFlag(x) != d38mod.d38_signFlag(y), "");
    const cmp = d38_cmpMag(x, y);
    if (cmp > 0) {
        return d38_subMagUnalignedFnzFnz(d38mod.d38_signFlag(x), x, y);
    } else if (cmp < 0) {
        return d38_subMagUnalignedFnzFnz(d38mod.d38_signFlag(y), y, x);
    }
    return d38mod.D38_ZERO;
}

pub fn d38_add(x: D38, y: D38) D38 {
    // A zero operand short-circuits (the alignment paths would shred precision).
    if (d38mod.d38_isZero(y)) return x;
    if (d38mod.d38_isZero(x)) return y;
    if (x.qExpAndSignBit == y.qExpAndSignBit) {
        return d38_addAlignedLikeSign(x, y);
    }
    if (d38mod.d38_qExp(x) == d38mod.d38_qExp(y)) {
        return d38_addAlignedUnlikeSign(x, y);
    }
    if (d38mod.d38_signFlag(x) == d38mod.d38_signFlag(y)) {
        return d38_addUnalignedLikeSign(x, y);
    }
    return d38_addUnalignedUnlikeSign(x, y);
}

pub fn d38_subtract(x: D38, y: D38) D38 {
    return d38_add(x, d38mod.d38_negated(y));
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

fn d38eq(d: D38, sign: bool, qExp: i64, coeff: u128) bool {
    return (d38mod.d38_signFlag(d) == sign) and (d38mod.d38_qExp(d) == qExp) and (d38mod.d38_u128(d).v == coeff);
}

test "aligned like-sign add" {
    // 12e0 + 34e0 = 46e0.
    const r = d38_add(d38mod.d38_fromSignQExp_64x64(false, 0, 12, 0), d38mod.d38_fromSignQExp_64x64(false, 0, 34, 0));
    try expect(d38eq(r, false, 0, 46));
}

test "aligned unlike-sign cancellation" {
    const r = d38_add(d38mod.d38_fromSignQExp_64x64(false, 0, 5, 0), d38mod.d38_fromSignQExp_64x64(true, 0, 5, 0));
    try expect(d38mod.d38_isZero(r));
    // 8 - 3 = 5.
    const r2 = d38_subtract(d38mod.d38_fromSignQExp_64x64(false, 0, 8, 0), d38mod.d38_fromSignQExp_64x64(false, 0, 3, 0));
    try expect(d38eq(r2, false, 0, 5));
    // 3 - 8 = -5.
    const r3 = d38_subtract(d38mod.d38_fromSignQExp_64x64(false, 0, 3, 0), d38mod.d38_fromSignQExp_64x64(false, 0, 8, 0));
    try expect(d38eq(r3, true, 0, 5));
}

test "unaligned add folds residue" {
    // 1e0 + 1e-38 : the tiny operand is below precision → residue, result ~1.
    const big = d38mod.d38_fromSignQExp_64x64(false, 0, 1, 0);
    const tiny = d38mod.d38_fromSignQExp_64x64(false, -38, 1, 0);
    const r = d38_add(big, tiny);
    // Result normalizes to 38 digits: 1 followed by ~zeros, coefficient 10^37, qExp -37.
    try expect(d38mod.d38_sciExp(r) == 0); // magnitude ~1
    // 100 + 25e-1 (=2.5) : 102.5 → round-half-even. 1000 (e-1) + 25 (e-1) = 1025e-1.
    const a = d38mod.d38_fromSignQExp_64x64(false, 2, 1, 0); // 100
    const b = d38mod.d38_fromSignQExp_64x64(false, -1, 25, 0); // 2.5
    const s = d38_add(a, b);
    try expect(d38eq(s, false, -1, 1025));
}

test "unaligned subtract with borrow" {
    // 1000 - 0.001 = 999.999 = 999999e-3.
    const a = d38mod.d38_fromSignQExp_64x64(false, 3, 1, 0); // 1000
    const b = d38mod.d38_fromSignQExp_64x64(false, -3, 1, 0); // 0.001
    const r = d38_subtract(a, b);
    try expect(d38eq(r, false, -3, 999999));
}
