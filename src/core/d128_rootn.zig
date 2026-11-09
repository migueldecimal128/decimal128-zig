//! IEEE 754-2019 §9.2 rootn(x, n) = x^(1/n) for integer n != 0. When |n| is a
//! power of two, take sqrt repeatedly (then the reciprocal for n < 0): in D48
//! with one final round when that is two or more steps, as single D128
//! operations for n = 2 and n = ±1. Otherwise |x|^(1/n) via pow, restoring the
//! sign for odd n. Correctly rounded except in the documented 1-ulp gap near 1 in
//! directed modes (CrossPlatformArchitecture.md §12).
//!
//! n is i64 and every value of it is valid (D48ZigWorkOrder.md Z-8, Rust R-9):
//! |n| is u64, so n = minInt(i64) gives shifts = 63, and rootnExact's exponent
//! arithmetic (q·2^shifts) is i128.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const forMagnitude = @import("round.zig").forMagnitude;
const nc = @import("d128_non_computational.zig");
const divmod = @import("d128_arith_div.zig");
const sqrtmod = @import("d128_sqrt.zig");
const pow = @import("d128_pow.zig");
const verify = @import("../verify.zig").verify;
const d48mod = @import("d48.zig");
const d48div = @import("d48_div.zig");
const d48sqrt = @import("d48_sqrt.zig");
const logd48 = @import("d128_log_d48.zig");
const decide = @import("d48_decide.zig");
const U128 = @import("../primitive/u128.zig").U128;
const U320 = @import("../primitive/u320.zig").U320;

/// x^(±1/2^shifts) for x > 0 over D48, rounded once. The boundary test
/// gates the exactness check (rootnExact); a result it doesn't decide is rounded
/// as is, and is inexact. Error bound: each sqrt halves the error so far and adds ½ ulp
/// (< 1 ulp in total), 1/z adds ½: under 1.5 units; 40 leaves wide slack.
fn rootnChain_d48(x: D128, shifts: i64, invert: bool, rounding: Round, ctxnull: ?*Context) D128 {
    var z = logd48.d48_fromD128(x, false);
    var j: i64 = 0;
    while (j < shifts) : (j += 1) z = d48sqrt.d48_sqrt(z);
    if (invert) z = d48div.d48_divide(d48mod.d48_fromInt32(1), z);
    if (decide.d48_ambiguous(d48mod.d48_u320(z), d48mod.d48_qExp(z), U320.fromDw0(40))) {
        // Near a boundary. An exact root lands on a 34-digit point: check it exactly.
        const candidate = decide.finalizeD48_ctxnull(z, Round.ROUND_TIES_TO_EVEN, null);
        if (rootnExact(x, shifts, invert, candidate, rounding, ctxnull)) |exact| return exact;
    }
    // Not exact (an exact root is always ambiguous, and rootnExact found it).
    return decide.d48_forceInexact(decide.finalizeD48_ctxnull(z, rounding, ctxnull), ctxnull);
}

fn stripTens(cIn: u128, qIn: i64) struct { c: u128, q: i64 } {
    var c = cIn;
    var q = qIn;
    while ((c != 0) and (c % 10 == 0)) {
        c /= 10;
        q += 1;
    }
    return .{ .c = c, .q = q };
}

/// If y = candidate is exactly x^(±1/2^shifts), return it at the exponent closest
/// to the preferred one the D128 chain would give (sqrt: floor(Q/2) per step;
/// 1/z: −Q(z)). Exact test in integers: y^(2^s) == x, or y^(2^s)·x == 1.
fn rootnExact(x: D128, shifts: i64, invert: bool, candidate: D128, rounding: Round, ctxnull: ?*Context) ?D128 {
    if (!d.d128_isFNZ(candidate)) return null;
    const ys = stripTens(d.d128_u128(candidate).v, d.d128_qExp(candidate));
    const xs = stripTens(d.d128_u128(x).v, d.d128_qExp(x));
    // P = y_s^(2^s), abandoned once it can no longer match x (> 2^768 bits).
    var p: u768 = ys.c;
    var j: i64 = 0;
    while (j < shifts) : (j += 1) {
        if (@clz(p) < 384) return null;
        p *= p;
    }
    const qPow: i128 = @as(i128, ys.q) << @intCast(shifts);
    if (!invert) {
        if ((p != xs.c) or (qPow != xs.q)) return null;
    } else {
        // y^(2^s) · x = P·c_x · 10^(qPow + q_x) must equal 1.
        const k = -(qPow + xs.q);
        if ((k < 0) or (k > 231)) return null;
        if (@clz(p) < 128) return null;
        if (p * xs.c != std.math.pow(u768, 10, @intCast(k))) return null;
    }
    var preferred = d.d128_qExp(x);
    j = 0;
    while (j < shifts) : (j += 1) preferred = @divFloor(preferred, 2);
    if (invert) preferred = -preferred;
    return decide.d48_exactWithPreferred(false, U128{ .v = ys.c }, ys.q, preferred, rounding, ctxnull);
}

fn rootnFNZ(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    // |n| as an unsigned magnitude (defined for minInt(i64)).
    const nAbs: u64 = @abs(n);

    if (@popCount(nAbs) == 1) {
        // |n| a power of two: sqrt applied `shifts` times.
        const shifts: i64 = @ctz(nAbs);
        // When the D128 path below would round more than once (two or more sqrt
        // steps, or a sqrt followed by 1/z), run the whole chain in D48 and round
        // once. n = 2 and n = ±1 stay single D128 operations.
        const steps = shifts + @intFromBool(n < 0);
        if (steps >= 2) return rootnChain_d48(x, shifts, n < 0, rounding, ctxnull);
        var z = x;
        var i: i64 = 0;
        while (i < shifts) : (i += 1) {
            z = if (i == shifts - 1) sqrtmod.d128_sqrt_rnd_ctxnull(z, rounding, ctxnull) else sqrtmod.d128_sqrt_tte(z);
        }
        if (n < 0) {
            z = divmod.d128_divide_rnd_ctxnull(d.d128_fromInt64(1), z, rounding, ctxnull);
        }
        return z;
    }

    // General case: |x|^(1/n), sign restored for odd n.
    const absX = nc.d128_abs(x);
    const nReciprocal = divmod.d128_divide_tte(d.d128_fromInt64(1), d.d128_fromInt64(n));
    const z = pow.d128_pow_rnd_ctxnull(absX, nReciprocal, forMagnitude(rounding, d.d128_signFlag(x)), ctxnull);
    return if (d.d128_signFlag(x)) nc.d128_negate(z) else z;
}

pub fn d128_rootn_rnd_ctxnull(x: D128, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    if (n == 0) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .ROOTN_BAD_ARGS);
    }
    const xSign = d.d128_signFlag(x);
    const nIsOdd = (n & 1) != 0;

    if (d.d128_isFIN(x)) {
        if (d.d128_isZER(x)) {
            const resultSign = nIsOdd and xSign;
            if (n < 0) {
                return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, resultSign);
            }
            return d.d128_zero(resultSign, 0);
        }
        if (xSign and !nIsOdd) {
            return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .ROOTN_BAD_ARGS); // even root of negative
        }
        return rootnFNZ(x, n, rounding, ctxnull);
    }
    if (d.d128_isNAN(x)) {
        return ctx_mod.ctxNanOperand1_ctxnull(ctxnull, x);
    }
    verify(d.d128_isINF(x), "");
    if (xSign and nIsOdd) {
        return if (n < 0) d.d128_zero(true, 0) else d.D128_NEG_INFINITY;
    }
    if (xSign) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .ROOTN_BAD_ARGS); // −inf, even n
    }
    return if (n < 0) d.d128_zero(false, 0) else d.D128_POS_INFINITY; // +inf
}

pub fn d128_rootn_tte(x: D128, n: i64) D128 {
    return d128_rootn_rnd_ctxnull(x, n, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_rootn_rnd(x: D128, n: i64, rnd: Round) D128 {
    return d128_rootn_rnd_ctxnull(x, n, rnd, null);
}
pub fn d128_rootn_ctx(x: D128, n: i64, ctx: *Context) D128 {
    return d128_rootn_rnd_ctxnull(x, n, ctx.round, ctx);
}

// MARK: - Tests

const print = @import("d128_print.zig");
const expect = std.testing.expect;

fn approx(x: D128, comptime lit: []const u8) bool {
    var buf: [64]u8 = undefined;
    const nn = print.d128_format(x, print.FORMAT_AUTO, &buf);
    return std.mem.startsWith(u8, buf[0..@intCast(nn)], lit);
}

test "rootn power-of-two and general" {
    // rootn(16, 4) = 2 (two sqrts).
    try expect(approx(d128_rootn_tte(d.decimalFNZ_64x64(false, 0, 16, 0), 4), "2"));
    // rootn(27, 3) = 3 (general, via pow).
    try expect(approx(d128_rootn_tte(d.decimalFNZ_64x64(false, 0, 27, 0), 3), "3"));
    // rootn(-8, 3) = -2 (odd root of negative).
    const r = d128_rootn_tte(d.decimalFNZ_64x64(true, 0, 8, 0), 3);
    try expect(d.d128_isNegative(r) and approx(nc.d128_abs(r), "2"));
}

test "rootn special cases" {
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    // rootn(x, 0) → NaN + invalid.
    try expect(d.d128_isQNAN(d128_rootn_ctx(d.decimalFNZ_64x64(false, 0, 5, 0), 0, &ctx)) and ctx.isSet(.INVALID_OPERATION));
    // even root of negative → NaN.
    try expect(d.d128_isQNAN(d128_rootn_tte(d.decimalFNZ_64x64(true, 0, 4, 0), 2)));
    // rootn(0, 2) = 0; rootn(0, -1) = +inf.
    try expect(d.d128_isZER(d128_rootn_tte(d.d128_zero(false, 0), 2)));
    try expect(d.d128_isINF(d128_rootn_tte(d.d128_zero(false, 0), -1)));
}
