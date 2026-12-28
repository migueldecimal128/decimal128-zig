// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! pow(x, y) = e^(y ln x) in fixed point, decimal128-c-libbid's method: ln x in 256-bit
//! fixed point, times y, then e^u to 34 digits with an error below 2^-42 of a unit in the
//! last place. That error decides the rounding of nearly every result. Ported from
//! decimal128-c (core/src/D128PowFixedPoint.c), which ported it from decimal128-c-libbid
//! 7180e91 (src/bid128_transcendental.c, d128bid_pow, from "|u| = |y ln x|" to expFixed).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const Context = @import("context.zig").Context;
const Round = @import("round.zig").Round;
const finalize = @import("finalize.zig");
const residue = @import("../primitive/residue.zig");
const U128 = @import("../primitive/u128.zig").U128;
const ft = @import("finalize_tte.zig"); // p10lo, pow10_4, bitLen_u64, digitLen_u128
const fx = @import("fixed_point_exp_log.zig");
const mpe = @import("multi_precision_elementary.zig"); // powerOfTen128
const tables = @import("../primitive/elementary_tables.zig");

/// x^y for a finite x > 0 other than 1 and a finite nonzero y that is not an integer: the
/// correctly rounded result when the fixed-point value decides the rounding. null, with no
/// flags, when it does not: an exact result (which takes the preferred exponent), one
/// within the error of half way between two decimal128 values, a result near or beyond
/// the ends of the range, or |y ln x| below 10^-36. The caller computes those another way.
pub fn d128_powFixedPoint(x: D128, y: D128, rounding: Round, ctxnull: ?*Context) ?D128 {
    const c: u128 = d.d128_u128(x).v;
    const yc: u128 = d.d128_u128(y).v;
    const q = d.d128_qExp(x);
    const yq = d.d128_qExp(y);
    const yneg = d.d128_signFlag(y);

    // |u| = |y ln x|. ln x is from 10^-34 to 14300 in size.
    const ysci = yq + ft.digitLen_u128(@truncate(yc), @truncate(yc >> 64)) - 1;
    var m = [4]u64{ 0, 0, 0, 0 };
    var shift: i64 = 192;
    var lneg: bool = undefined;
    const unit: u128 = if ((q <= 0) and (q >= -34)) mpe.powerOfTen128(-q) else 0;
    const dd = if (c > unit) c - unit else unit - c;
    if (dd == 0) return null; // x = 1
    if (dd < (unit >> 16)) {
        lneg = c < unit;
        shift = fx.lnNear1(dd, q, lneg, &m);
    } else {
        const e: i64 = 127 - @as(i64, @clz(c));
        const cf: u128 = if (e == 0) 0 else c << @intCast(128 - e);
        var v = [3]u64{ 0, @truncate(cf), @truncate(cf >> 64) };
        fx.addMultiple(&m, &tables.FIXED_LN10, 2, q);
        fx.addMultiple(&m, &tables.FIXED_LN2, 0, e);
        fx.lnCore(&v, &m);
        lneg = @as(i64, @bitCast(m[3])) < 0;
        if (lneg) fx.neg_u64Array(&m, 4);
    }
    const neg = lneg != yneg;
    var size: f64 = 0;
    if ((ysci > -50) and (ysci < 50)) {
        const l = std.math.ldexp(@as(f64, @floatFromInt(m[3])) * 0x1p64 + @as(f64, @floatFromInt(m[2])), @intCast(128 - shift));
        size = l * @as(f64, @floatFromInt(yc)) * std.math.pow(f64, 10, @floatFromInt(yq));
    } else if (ysci >= 50) {
        size = 1e9;
    }
    // Beyond the range, or so close to 1 that the result is 1 nudged: the caller's.
    if ((size > 14300) or (size < 1e-36)) return null;

    // u with 256 fraction bits. The error of ln x is below 2^-189, or 2^-172 of it as ln x
    // is at least 2^-17, and u is below 2^14, so e^u is off by less than 2^-45 of a unit in
    // the last place.
    var p: [7]u64 = undefined;
    var w: [11]u64 = undefined;
    var o: [5]u64 = undefined;
    const ycw = [2]u64{ @truncate(yc), @truncate(yc >> 64) };
    p[0] = 0; // 64 more fraction bits
    fx.mul_u64Array(@as([*]u64, &p) + 1, &m, 4, &ycw, 2);
    shift += 64;
    if (yq >= 0) {
        const t = ft.pow10_4(yq);
        fx.mul_u64Array(&w, &p, 7, &t, 4);
    } else {
        const j = (15 - yq) >> 4;
        const tens = [1]u64{ft.p10lo(16 * j + yq)};
        var s: [7]u64 = undefined;
        fx.mul_u64Array(&w, &p, 7, &tens, 1);
        // The lowest word is 0, and the highest too: m yc < 2^240 2^113, and 10^15 more
        // fits.
        for (0..7) |i| s[i] = w[i + 1];
        shift -= 64;
        const ju: usize = @intCast(j);
        fx.mul_u64Array(&w, &s, 7, &tables.FIXED_P10[ju], 4);
        shift += tables.FIXED_P10_SHIFT[ju];
    }
    fx.shr_u64Array(&o, 5, &w, 11, shift - 256);

    const r = fx.expFixed(&o, neg, 0, false, 42) orelse return null;
    // The fraction after z is neither 0 nor a half (expFixed), so the residue is one of the
    // two.
    return finalize.finalize_128_ctxnull(false, r.e10, U128{ .v = r.z }, if (r.aboveHalf) residue.RESIDUE_GT_HALF else residue.RESIDUE_LT_HALF, rounding, ctxnull);
}
