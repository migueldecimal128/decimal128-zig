// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! IEEE 754-2019 §9.2 pown(x, n) = x^n, Go's math/decimal Pown: the special cases and the
//! exact powers decided from the coefficients, and the rest computed in multiple
//! precision (multi_precision_elementary.zig) and rounded once, so that the results are
//! Go's bit for bit under ties to even. Go rounds only to nearest with ties to even; the
//! other rounding directions round the same 37 digits and sticky bit, which serve any
//! direction. The flags are the port's: zero to a negative power is a division by zero,
//! and the rounding signals inexact, overflow and underflow. Ported from decimal128-c
//! (core/src/D128Pown.c).
//!
//! In Zig: n is i64 and every value of it is valid: |n| is taken as u64 (@abs), so n =
//! minInt(i64) needs no special case.

const dpw = @import("../primitive/div_pow10_u64_reciprocal.zig"); // udiv128_pow10, udiv128by64_pow10
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const finalize = @import("finalize.zig");
const divmod = @import("d128_arith_div.zig");
const mul = @import("d128_arith_mul.zig");
const tables = @import("../primitive/primitive_tables.zig");
const arith = @import("../primitive/u128_arith.zig");
const U128 = @import("../primitive/u128.zig").U128;
const ft = @import("finalize_tte.zig"); // mul64, add64, bitLen_u64, p10lo
const mpe = @import("multi_precision_elementary.zig");
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

// MARK: - small n: the exact power, rounded once

/// The exact path keeps c^|n| whole when it fits in this many bits (16 words).
const EXACT_POWER_MAX_BITS: u64 = 1024;
const EXACT_POWER_MAX_U64_COUNT: usize = EXACT_POWER_MAX_BITS / 64;

/// The digits the exact path hands to the rounding: the format's 34 and 3 more, as the
/// multiple-precision path does, so a nonzero remainder below them only needs to be
/// marked (RESIDUE_LT_HALF), never compared with a half.
const EXACT_POWER_KEPT_DIGITS: i64 = 37;

fn trimmedU64Count(words: [*]const u64, countIn: usize) usize {
    var count = countIn;
    while (count > 0 and words[count - 1] == 0) {
        count -= 1;
    }
    return count;
}

fn u64StringBitLength(words: [*]const u64, count: usize) i64 {
    return if (count == 0) 0 else 64 * @as(i64, @intCast(count - 1)) + ft.bitLen_u64(words[count - 1]);
}

/// multiplyU64Strings sets product (room for aCount + bCount words) to a * b and returns
/// its word count without leading zero words.
fn multiplyU64Strings(product: [*]u64, a: [*]const u64, aCount: usize, b: [*]const u64, bCount: usize) usize {
    @memset(product[0 .. aCount + bCount], 0);
    for (0..aCount) |i| {
        var carry: u64 = 0;
        for (0..bCount) |j| {
            const p = ft.mul64(a[i], b[j]);
            const s1 = ft.add64(p.lo, product[i + j], 0);
            const s2 = ft.add64(s1.v, carry, 0);
            product[i + j] = s2.v;
            carry = p.hi +% s1.c +% s2.c;
        }
        product[i + bCount] = carry;
    }
    return trimmedU64Count(product, aCount + bCount);
}

/// multiplyU64StringBySmall multiplies words (count words, room for one more) by factor
/// in place and returns the new count.
fn multiplyU64StringBySmall(words: [*]u64, count: usize, factor: u64) usize {
    var carry: u64 = 0;
    for (0..count) |i| {
        const p = ft.mul64(words[i], factor);
        const s = ft.add64(p.lo, carry, 0);
        words[i] = s.v;
        carry = p.hi +% s.c;
    }
    words[count] = carry;
    return trimmedU64Count(words, count + 1);
}

/// powerOfTenU64String sets words (room for U64_STRING_MAX_COUNT) to 10^digits and returns
/// its word count.
fn powerOfTenU64String(words: [*]u64, digitsIn: i64) usize {
    var digits = digitsIn;
    words[0] = 1;
    var count: usize = 1;
    while (digits >= 19) : (digits -= 19) {
        count = multiplyU64StringBySmall(words, count, ft.p10lo(19));
    }
    if (digits > 0) {
        count = multiplyU64StringBySmall(words, count, ft.p10lo(digits));
    }
    return count;
}

/// exactCoefficientPower sets power (room for 2 * EXACT_POWER_MAX_U64_COUNT words) to
/// coefficient^count, by squaring and multiplying, and returns its word count. The caller
/// has checked that the power fits in EXACT_POWER_MAX_BITS.
fn exactCoefficientPower(power: [*]u64, coefficient: [*]const u64, coefficientU64Count: usize, count: u64) usize {
    var first: [2 * EXACT_POWER_MAX_U64_COUNT]u64 = undefined;
    var second: [2 * EXACT_POWER_MAX_U64_COUNT]u64 = undefined;
    var current: [*]u64 = &first;
    var next: [*]u64 = &second;
    for (0..coefficientU64Count) |i| current[i] = coefficient[i];
    var currentU64Count = coefficientU64Count;
    var bit = ft.bitLen_u64(count) - 2;
    while (bit >= 0) : (bit -= 1) {
        currentU64Count = multiplyU64Strings(next, current, currentU64Count, current, currentU64Count);
        var swap = current;
        current = next;
        next = swap;
        if (((count >> @intCast(bit)) & 1) != 0) {
            currentU64Count = multiplyU64Strings(next, current, currentU64Count, coefficient, coefficientU64Count);
            swap = current;
            current = next;
            next = swap;
        }
    }
    for (0..currentU64Count) |i| power[i] = current[i];
    return currentU64Count;
}

/// decimalDigitsAtMost returns a lower bound on the number of decimal digits of a positive
/// integer of bitLength bits: the true count or one less.
fn decimalDigitsAtMost(bitLength: i64) i64 {
    return (((bitLength - 1) * 1233) >> 12) + 1;
}

/// pownByExactPower computes x^n, for a finite nonzero x and |n| >= 2, from the exact
/// integer power of x's coefficient, rounded once: correctly rounded, so the result is the
/// one Go gives. It returns null, and leaves the work to the multiple-precision path, when
/// the power would not fit in EXACT_POWER_MAX_BITS or when the result is exact (whose
/// exponent then follows the preferred one).
fn pownByExactPower(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) ?D128 {
    const c = d.d128_u128(x).v;
    var coefficient = [2]u64{ @truncate(c), @truncate(c >> 64) };
    var exponent = d.d128_qExp(x);
    // Without trailing zeros, the power has none either, so a power longer than the kept
    // digits is never exact.
    while (true) {
        const qr = dpw.udiv128by64_pow10(coefficient[1], coefficient[0], 1);
        if (qr.r != 0) {
            break;
        }
        coefficient[0] = qr.lo;
        coefficient[1] = qr.hi;
        exponent += 1;
    }
    const coefficientU64Count: usize = if (coefficient[1] != 0) 2 else 1;
    const count: u64 = @abs(n);
    const coefficientBits: u64 = @intCast(u64StringBitLength(&coefficient, coefficientU64Count));
    if (count > EXACT_POWER_MAX_BITS or coefficientBits * count > EXACT_POWER_MAX_BITS) {
        return null;
    }
    const negative = d.d128_signFlag(x) and (n & 1) != 0;
    var power: [2 * EXACT_POWER_MAX_U64_COUNT + 1]u64 = undefined;
    const powerU64Count = exactCoefficientPower(&power, &coefficient, coefficientU64Count, count);
    const powerBits = u64StringBitLength(&power, powerU64Count);
    const powerExponent = exponent * @as(i64, @intCast(count));
    var remainderNonzero = false;
    var kept: [mpe.U64_STRING_MAX_COUNT]u64 = undefined;
    var keptExponent: i64 = 0;
    var ten: [mpe.U64_STRING_MAX_COUNT]u64 = undefined;
    if (n > 0) {
        if (powerBits <= 126) {
            return null; // at most 38 digits: exact, or the multiple-precision path is as quick
        }
        // Drop all but the first 37 or 38 digits: power / 10^dropped.
        const dropped = decimalDigitsAtMost(powerBits) - EXACT_POWER_KEPT_DIGITS;
        const tenU64Count = powerOfTenU64String(&ten, dropped);
        remainderNonzero = mpe.divideU64Strings(&kept, &power, powerU64Count, &ten, tenU64Count);
        keptExponent = powerExponent + dropped;
    } else {
        // 1 / (power * 10^powerExponent) = (10^scale / power) * 10^(-scale - powerExponent),
        // with scale such that the quotient has 36 or 37 digits.
        const scale = decimalDigitsAtMost(powerBits) + EXACT_POWER_KEPT_DIGITS - 1;
        const tenU64Count = powerOfTenU64String(&ten, scale);
        remainderNonzero = mpe.divideU64Strings(&kept, &ten, tenU64Count, &power, powerU64Count);
        keptExponent = -scale - powerExponent;
    }
    if (!remainderNonzero) {
        return null; // exact: the multiple-precision path gives the preferred exponent
    }
    // keptExponent is within a few million of zero: |exponent| <= 6177 + 33 and count <=
    // EXACT_POWER_MAX_BITS; finalize overflows or underflows it as needed.
    const keptCoefficient = U128{ .v = (@as(u128, kept[1]) << 64) | kept[0] };
    return finalize.finalize_128_ctxnull(negative, keptExponent, keptCoefficient, residue.RESIDUE_LT_HALF, rounding, ctxnull);
}

// MARK: - entries

pub fn d128_pown_tte(x: D128, n: i64) D128 {
    return d128_pown_rnd_ctxnull(x, n, Round.ROUND_TIES_TO_EVEN, null);
}

pub fn d128_pown_rnd(x: D128, n: i64, rnd: Round) D128 {
    return d128_pown_rnd_ctxnull(x, n, rnd, null);
}

pub fn d128_pown_ctx(x: D128, n: i64, ctx: *Context) D128 {
    return d128_pown_rnd_ctxnull(x, n, ctx.round, ctx);
}

/// IEEE 754-2019 Section 9.2 pown(x, n): x raised to a signed integer power, correctly
/// rounded in every rounding direction.
pub fn d128_pown_rnd_ctxnull(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (rounding.code == Round.ROUND_05_UP.code) {
        // Cold route: toward zero, then fix the last digit (round05_up.zig).
        var local = Flags.new();
        var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
        const t = d128_pown_rnd_ctxnull(x, n, Round.ROUND_TOWARD_ZERO, &tz);
        return round05Up.round05Up_finish_ctxnull(t, &local, ctxnull);
    }
    if (d.d128_isNaN(x)) {
        // pown(x, 0) is 1 unless x is a signaling NaN (IEEE 754-2019 §9.2).
        if (n == 0 and d.d128_isQuietNaN(x)) {
            return d.d128_fromInt64(1);
        }
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    if (d.d128_isFinite(x) and !d.d128_isZero(x)) {
        // One correctly rounded operation, whose preferred exponent is pown's n * Q(x): the
        // same result as the evaluation below, without it.
        switch (n) {
            1 => return x,
            2 => return mul.d128_square_rnd_ctxnull(x, rounding, ctxnull),
            -1 => return divmod.d128_divide_rnd_ctxnull(d.d128_fromInt64(1), x, rounding, ctxnull),
            0 => return d.d128_fromInt64(1),
            else => if (pownByExactPower(x, n, rounding, ctxnull)) |result| return result,
        }
    }
    const dx = mpe.unpackedFromD128(x);
    const r = mpe.multiPrecisionPown128(dx, n);
    if (r.value.kind == .infinity) {
        if (dx.kind == .finite) {
            return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, r.value.negative); // 0^(n<0)
        }
        return d.d128_infinity(r.value.negative); // inf^(n>0)
    }
    // The coefficient has 37 digits when sticky is set, so the rounding drops at least
    // three and the fraction below its last digit only breaks a tie among them.
    return mpe.roundUnroundedResult_ctxnull(r, rounding, ctxnull);
}

// MARK: - exact builders

/// +/-1 carrying quantum exponent `qExp` (in [-33, 0]); coefficient is 10^(-qExp).
pub fn d128_oneWithQExp(sign: bool, qExp: i64) D128 {
    const p = -qExp;
    const coeff = arith.fromLoHi_128_64x64(tables.pow10_128_dw0(p), tables.pow10_128_dw1(p));
    return D128.from_sign_qexp_coeff(sign, qExp, coeff);
}
