//! pow(x, y) = exp10(y·log10(x)), full 38-digit precision through the product so
//! the result is rounded exactly once. Integer exponents route to pown; the
//! special classes and the GDAS preferred exponent match the Swift reference.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const d38mod = @import("d38.zig");
const D38 = d38mod.D38;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const compare = @import("d128_arith_compare.zig");
const exp = @import("d128_exp.zig");
const log = @import("d128_log.zig");
const pown = @import("d128_pown.zig");
const strip = @import("d128_strip_trailing_zeros.zig");
const toint = @import("d128_to_integral.zig");
const d38round = @import("d38_round_to_integral.zig");
const div_pow10 = @import("div_pow10.zig");
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const wide_d48 = @import("build_options").wide_d48;
const d48mod = @import("d48.zig");
const logd48 = @import("d128_log_d48.zig");
const expd48 = @import("d128_exp_d48.zig");

const Q_MAX: i64 = 6111;
const Q_TINY: i64 = -6176;
const INT32_MIN: i64 = std.math.minInt(i32);
const INT32_MAX: i64 = std.math.maxInt(i32);

fn d128_isExactIntegral(x: D128) bool {
    if (!d.d128_isFIN(x)) return false;
    if (d.d128_isZER(x)) return true;
    const q = d.d128_qExp(x);
    if (q >= 0) return true;
    const drop = -q;
    const digitLen = d.d128_digitLen(x);
    if (drop >= digitLen) return false; // |x| < 1, nonzero
    const qr = div_pow10.div_128_pow10_q128res(d.d128_u128(x), drop);
    return qr.residue == residue.RESIDUE_EXACT;
}

fn d128_isOddIntegral(x: D128) bool {
    const q = d.d128_qExp(x);
    if (q > 0) return false; // a multiple of 10
    const c = d.d128_u128(x);
    if (q == 0) return (c.dw0() & 1) != 0;
    const qr = div_pow10.div_128_pow10_q128res(c, -q);
    return (qr.quotDw0 & 1) != 0;
}

fn powZerFnz(y: D128, ctxnull: ?*Context) D128 {
    if (d.d128_signFlag(y)) return ctx_mod.ctxSignalDivByZero_ctxnull(ctxnull, false); // y<0 → +inf
    return d.d128_zero(false, 0); // y>0 → +0
}

fn powInfFnz(y: D128) D128 {
    if (d.d128_signFlag(y)) return d.d128_zero(false, 0); // y<0 → +0
    return d.D128_POS_INFINITY; // y>0 → +inf
}

fn powFnzInf(x: D128, y: D128) D128 {
    if (d.d128_isFNZ(x) and (compare.cmpMagFnzFnz(x, d.d128_fromInt64(1)) == 0)) return d.d128_fromInt64(1);
    const xLessThanOne = d.d128_isFNZ(x) and (d.d128_sciExp(x) < 0);
    const yNeg = d.d128_signFlag(y);
    return if (xLessThanOne != yNeg) d.d128_zero(false, 0) else d.D128_POS_INFINITY;
}

fn applyPreferredScale(x: D128, preferredQExp: i64) D128 {
    const xQ = d.d128_qExp(x);
    const qDelta = xQ - preferredQExp;
    if (qDelta == 0) return x;
    if (qDelta > 0) {
        var headroom = 34 - d.d128_digitLen(x);
        const hr2 = xQ - Q_TINY;
        if (hr2 < headroom) headroom = hr2;
        if (qDelta <= headroom) {
            const c = d.d128_u128(x);
            const scaled = mulPow10_128_128(c.dw0(), c.dw1(), qDelta);
            return d.decimalFNZ_64x64(d.d128_signFlag(x), xQ - qDelta, scaled.dw0(), scaled.dw1());
        }
        return x;
    }
    return strip.d128_stripTrailingZeros(x, -qDelta);
}

fn powPreferredQExp(x: D128, y: D128, yd: D38) i64 {
    const qX = d.d128_qExp(x);
    if (qX == 0) return 0;
    if (d.d128_sciExp(y) >= 5) return if (d.d128_signFlag(y)) Q_TINY else Q_MAX;
    const prod = d38mod.d38_multiply(yd, d38mod.d38_fromInt32(qX));
    const floored = d38round.d38_roundToIntegralTowardNegative(prod);
    var l = d38round.d38_toLongOrMin(floored);
    if (l > Q_MAX) l = Q_MAX;
    if (l < Q_TINY) l = Q_TINY;
    return l;
}

fn powFnzFnz(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_signFlag(x)) {
        return ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .POWER_OF_NEG_BASE_NON_INTEGER_EXPONENT);
    }
    const xd = d38mod.d38_fromSignQExp_64x64(false, d.d128_qExp(x), x.ubdLo64, d.d128_hi49(x));
    const yd = d38mod.d38_fromSignQExp_64x64(d.d128_signFlag(y), d.d128_qExp(y), y.ubdLo64, d.d128_hi49(y));

    // The preferred exponent (powPreferredQExp) stays on D38: y·Q(x) is exact there.
    const result = if (comptime wide_d48) blk: {
        const log10X48 = logd48.d48_logMagnitude(logd48.d48_fromD128(x, false), true);
        const yLog10X48 = d48mod.d48_multiply(logd48.d48_fromD128(y, d.d128_signFlag(y)), log10X48);
        break :blk expd48.powFromD48(x, y, yLog10X48, rounding, ctxnull);
    } else blk: {
        const log10X = log.d38_logMagnitude(xd, true);
        const yLog10X = d38mod.d38_multiply(yd, log10X);
        break :blk exp.d128_exp10_from_d38(yLog10X, rounding, ctxnull);
    };

    if (d.d128_isFNZ(result)) {
        return applyPreferredScale(result, powPreferredQExp(x, y, yd));
    }
    return result;
}

pub fn d128_pow_rnd_ctxnull(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (d128_isExactIntegral(y)) {
        const n = toint.d128_toInt64TowardZero_ctxnull(y, null);
        if ((n > INT32_MIN) and (n <= INT32_MAX)) {
            return pown.d128_pown_rnd_ctxnull(x, n, rounding, ctxnull);
        }
        if (d.d128_isFNZ(x) and (compare.cmpMagFnzFnz(x, d.d128_fromInt64(1)) == 0)) {
            const neg = d.d128_signFlag(x) and d128_isOddIntegral(y);
            return if (neg) d.d128_fromInt64(-1) else d.d128_fromInt64(1);
        }
    }

    if (d.d128_isNAN(x) or d.d128_isNAN(y)) {
        // pow(1, qNaN) = 1 with no exception (IEEE 754-2019 §9.2).
        if (d.d128_isFNZ(x) and !d.d128_signFlag(x) and d.d128_isQNAN(y) and (compare.cmpMagFnzFnz(x, d.d128_fromInt64(1)) == 0)) {
            return d.d128_fromInt64(1);
        }
        return ctx_mod.ctxNanOperand2_ctxnull(ctxnull, x, y);
    }

    if (d.d128_isZER(x)) {
        if (d.d128_isINF(y)) {
            return if (d.d128_signFlag(y)) d.D128_POS_INFINITY else d.d128_zero(false, 0);
        }
        return powZerFnz(y, ctxnull);
    }
    if (d.d128_isINF(x)) {
        if (d.d128_isINF(y)) return powFnzInf(x, y);
        return powInfFnz(y);
    }
    if (d.d128_isINF(y)) {
        return powFnzInf(x, y);
    }
    return powFnzFnz(x, y, rounding, ctxnull);
}

pub fn d128_pow_tte(x: D128, y: D128) D128 {
    return d128_pow_rnd_ctxnull(x, y, Round.ROUND_TIES_TO_EVEN, null);
}
pub fn d128_pow_rnd(x: D128, y: D128, rnd: Round) D128 {
    return d128_pow_rnd_ctxnull(x, y, rnd, null);
}
pub fn d128_pow_ctx(x: D128, y: D128, ctx: *Context) D128 {
    return d128_pow_rnd_ctxnull(x, y, ctx.round, ctx);
}

// MARK: - Tests

const print = @import("d128_print.zig");
const expect = std.testing.expect;

fn approx(x: D128, comptime lit: []const u8) bool {
    var buf: [64]u8 = undefined;
    const n = print.d128_format(x, print.FORMAT_AUTO, &buf);
    return std.mem.startsWith(u8, buf[0..@intCast(n)], lit);
}

test "pow with integer exponents routes to pown" {
    // 2^10 = 1024, 3^-2 = 0.111...
    try expect(d.d128_u128(d128_pow_tte(d.decimalFNZ_64x64(false, 0, 2, 0), d.decimalFNZ_64x64(false, 0, 10, 0))).v == 1024);
    // 9^0.5 = 3.
    try expect(approx(d128_pow_tte(d.decimalFNZ_64x64(false, 0, 9, 0), d.decimalFNZ_64x64(false, -1, 5, 0)), "3"));
}

test "pow with fractional exponents" {
    // 2^0.5 = sqrt(2) ≈ 1.41421356237309504880168872420...
    try expect(approx(d128_pow_tte(d.decimalFNZ_64x64(false, 0, 2, 0), d.decimalFNZ_64x64(false, -1, 5, 0)), "1.4142135623730950488016887242"));
    // pow(1, NaN) = 1 (no exception).
    try expect(d.d128_u128(d128_pow_tte(d.decimalFNZ_64x64(false, 0, 1, 0), d.D128_QNAN0)).v == 1);
    // pow(negative, non-integer) → NaN + invalid.
    var sink = @import("flags.zig").Flags.new();
    var ctx = Context.ieee754(&sink);
    try expect(d.d128_isQNAN(d128_pow_ctx(d.decimalFNZ_64x64(true, 0, 2, 0), d.decimalFNZ_64x64(false, -1, 5, 0), &ctx)) and ctx.isSet(.INVALID_OPERATION));
}
