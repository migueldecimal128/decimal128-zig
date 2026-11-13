//! D48 add/subtract (round-half-even, no flags). Mirrors d38_addsub.zig: aligns
//! operands by exponent, folding the smaller operand's shifted-out digits into a
//! residue, then routes through d48_finalize_320. Intermediates are U320
//! (Swift D48AddSub.swift).

const std = @import("std");
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const d48_cmpMag = @import("d48_compare.zig").d48_cmpMag;
const d48fin = @import("d48_finalize.zig");
const u320m = @import("../primitive/u320.zig");
const U320 = u320m.U320;
const mulm = @import("../primitive/u320_mul.zig");
const pow10m = @import("../primitive/u320_pow10.zig");
const recip = @import("../primitive/div_pow10_recipmul320.zig");
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const verify = @import("../verify.zig").verify;

inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}

pub fn d48_add(x: D48, y: D48) D48 {
    // A zero operand short-circuits (the alignment paths would shred precision).
    if (d48mod.d48_isZero(y)) {
        return x;
    }
    if (d48mod.d48_isZero(x)) {
        return y;
    }
    if (x.qExpAndSignBit == y.qExpAndSignBit) {
        return d48_addAlignedLikeSign(x, y);
    }
    if (d48mod.d48_qExp(x) == d48mod.d48_qExp(y)) {
        return d48_addAlignedUnlikeSign(x, y);
    }
    if (d48mod.d48_signFlag(x) == d48mod.d48_signFlag(y)) {
        return d48_addUnalignedLikeSign(x, y);
    }
    return d48_addUnalignedUnlikeSign(x, y);
}

pub fn d48_subtract(x: D48, y: D48) D48 {
    return d48_add(x, d48mod.d48_negated(y));
}

fn d48_addAlignedLikeSign(x: D48, y: D48) D48 {
    const sum = u320m.add_320_320x320(d48mod.d48_u320(x), d48mod.d48_u320(y));
    if (pow10m.cmp_int_320_pow10(sum, 48) < 0) {
        return d48mod.d48_fromQExpAndSignBit_160(x.qExpAndSignBit, sum.toU192());
    }
    return d48fin.d48_finalize_320(d48mod.d48_signFlag(x), d48mod.d48_qExp(x), sum, residue.RESIDUE_EXACT);
}

fn d48_addAlignedUnlikeSign(x: D48, y: D48) D48 {
    verify(d48mod.d48_qExp(x) == d48mod.d48_qExp(y), "");
    verify(d48mod.d48_signFlag(x) != d48mod.d48_signFlag(y), "");
    const xc = d48mod.d48_u320(x);
    const yc = d48mod.d48_u320(y);
    const c = u320m.cmp_int_320x320(xc, yc);
    if (c == 0) {
        return d48mod.D48_ZERO;
    }
    const swap = c < 0; // |x| < |y|: flip the sign
    const diff = if (swap) u320m.sub_320_320x320(yc, xc) else u320m.sub_320_320x320(xc, yc);
    return d48mod.d48_fromQExpAndSignBit_160(x.qExpAndSignBit ^ @as(i32, @intFromBool(swap)), diff.toU192());
}

fn d48_addUnalignedLikeSign(x: D48, y: D48) D48 {
    verify((d48mod.d48_digitLen(x) <= 48) and (d48mod.d48_digitLen(y) <= 48), "");
    verify(d48mod.d48_qExp(x) != d48mod.d48_qExp(y), "");
    verify(d48mod.d48_signFlag(x) == d48mod.d48_signFlag(y), "");

    var m: D48 = undefined;
    var n: D48 = undefined;
    if (d48mod.d48_qExp(x) > d48mod.d48_qExp(y)) {
        m = x;
        n = y;
    } else {
        m = y;
        n = x;
    }
    const mQ = d48mod.d48_qExp(m);
    const nQ = d48mod.d48_qExp(n);
    const mDigitLen = d48mod.d48_digitLen(m);
    const nDigitLen = d48mod.d48_digitLen(n);
    const qDelta = mQ - nQ;
    verify(qDelta > 0, "");
    const headroom = 48 - mDigitLen;
    const shiftLeft = imin(headroom, qDelta);
    var z = mulm.mulPow10_320(d48mod.d48_u320(m), shiftLeft);
    const qAlign = mQ - shiftLeft;
    const shiftRight = qAlign - nQ;
    var res: Residue = undefined;
    if (shiftRight == 0) {
        verify(shiftLeft > 0, "");
        z = u320m.add_320_320x320(z, d48mod.d48_u320(n));
        res = residue.RESIDUE_EXACT;
    } else if (shiftRight > nDigitLen) {
        res = if (d48mod.d48_isZero(n)) residue.RESIDUE_EXACT else residue.RESIDUE_LT_HALF;
    } else if (shiftRight == nDigitLen) {
        // n drops entirely: its residue against 10^nDigitLen (<= 10^48).
        res = pow10m.residueFromRemainderPow10_320(d48mod.d48_u320(n), nDigitLen);
    } else {
        const qr = recip.divPow10_q320res(d48mod.d48_u320(n), shiftRight);
        res = qr.residue;
        z = u320m.add_320_320x320(z, qr.quot());
    }
    return d48fin.d48_finalize_320(d48mod.d48_signFlag(m), qAlign, z, res);
}

fn d48_addUnalignedUnlikeSign(x: D48, y: D48) D48 {
    verify(d48mod.d48_qExp(x) != d48mod.d48_qExp(y), "");
    verify(d48mod.d48_signFlag(x) != d48mod.d48_signFlag(y), "");
    const cmp = d48_cmpMag(x, y);
    if (cmp > 0) {
        return d48_subMagUnalignedFnzFnz(d48mod.d48_signFlag(x), x, y);
    } else if (cmp < 0) {
        return d48_subMagUnalignedFnzFnz(d48mod.d48_signFlag(y), y, x);
    }
    return d48mod.D48_ZERO;
}

pub fn d48_subMagUnalignedFnzFnz(zSign: bool, m: D48, s: D48) D48 {
    verify(d48mod.d48_qExp(m) != d48mod.d48_qExp(s), "");
    verify(d48_cmpMag(m, s) > 0, "");
    const mQ = d48mod.d48_qExp(m);
    const mc = d48mod.d48_u320(m);
    const mDigitLen = pow10m.digitLen_320(mc);
    const sQ = d48mod.d48_qExp(s);
    const sc = d48mod.d48_u320(s);
    const sDigitLen = pow10m.digitLen_320(sc);
    const gap = mQ - sQ;

    if (gap < 0) {
        // |m| > |s| but qExp(m) < qExp(s): scale s up to m's qExp (exact, fits).
        const diff = u320m.sub_320_320x320(mc, mulm.mulPow10_320(sc, -gap));
        verify(pow10m.cmp_int_320_pow10(diff, 48) < 0, "");
        return d48mod.d48_fromSignQExp_160(zSign, mQ, diff.toU192());
    }

    verify(mDigitLen <= 48, "");
    verify(sDigitLen <= 48, "");
    const headroomWithGuard = 1 + 48 - mDigitLen;
    const shiftMLeft = imin(gap, headroomWithGuard);
    var z = mulm.mulPow10_320(mc, shiftMLeft);

    const qAlign = mQ - shiftMLeft;
    const shiftSRight = qAlign - sQ;
    verify(shiftSRight >= 0, "");

    var res: Residue = undefined;
    if (shiftSRight == 0) {
        z = u320m.sub_320_320x320(z, sc);
        res = residue.RESIDUE_EXACT;
    } else if (shiftSRight >= sDigitLen) {
        if (shiftSRight > sDigitLen) {
            res = residue.RESIDUE_GT_HALF;
        } else {
            // s drops entirely: its residue against 10^sDigitLen (<= 10^48).
            res = residue.residueSubtractionInverse(pow10m.residueFromRemainderPow10_320(sc, sDigitLen));
        }
        verify(res != residue.RESIDUE_EXACT, "");
        z = u320m.sub_320_320x320(z, U320.fromDw0(1));
    } else {
        const qr = recip.divPow10_q320res(sc, shiftSRight);
        z = u320m.sub_320_320x320(z, qr.quot());
        res = residue.residueSubtractionInverse(qr.residue);
        if (qr.residue != residue.RESIDUE_EXACT) {
            z = u320m.sub_320_320x320(z, U320.fromDw0(1));
        }
    }
    return d48fin.d48_finalize_320(zSign, qAlign, z, res);
}

// MARK: - Tests

const expect = std.testing.expect;

fn d48eq(d: D48, sign: bool, qExp: i64, coeff: u192) bool {
    return (d48mod.d48_signFlag(d) == sign) and (d48mod.d48_qExp(d) == qExp) and (d48mod.d48_u160(d).v == coeff);
}
fn f(sign: bool, qExp: i64, c: u192) D48 {
    return d48mod.d48_fromSignQExp_160(sign, qExp, .{ .v = c });
}

test "d48 aligned add / cancellation" {
    try expect(d48eq(d48_add(f(false, 0, 12), f(false, 0, 34)), false, 0, 46));
    try expect(d48mod.d48_isZero(d48_add(f(false, 0, 5), f(true, 0, 5))));
    try expect(d48eq(d48_subtract(f(false, 0, 3), f(false, 0, 8)), true, 0, 5));
}

test "d48 unaligned add / subtract" {
    try expect(d48eq(d48_add(f(false, 2, 1), f(false, -1, 25)), false, -1, 1025)); // 100 + 2.5
    try expect(d48eq(d48_subtract(f(false, 3, 1), f(false, -3, 1)), false, -3, 999999)); // 1000 - 0.001
    // 1 - 1e-60 = 0.(60 nines): rounds half-even at 48 digits back up to 1.000… (48 digits).
    const r = d48_subtract(f(false, 0, 1), f(false, -60, 1));
    try expect(d48eq(r, false, -47, std.math.pow(u192, 10, 47)));
    // 1 - 1e-48 = 0.(48 nines): exact in 48 digits.
    const r2 = d48_subtract(f(false, 0, 1), f(false, -48, 1));
    try expect(d48eq(r2, false, -48, std.math.pow(u192, 10, 48) - 1));
}
