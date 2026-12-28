// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// U128 vocabulary conformance (PrimitiveLayer.md Section 5), cross-checked
// against a wide-integer oracle. Operand pairs span the sign boundary and the
// carry/borrow boundary, where synthesized 128-bit arithmetic diverges from
// naive signed 64-bit work.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const a = @import("../primitive/u128_arith.zig");
const U128 = @import("../primitive/u128.zig").U128;
const subAbs_d128swap_128x128 = @import("../primitive/u256_addsub.zig").subAbs_d128swap_128x128;

// Representative limbs: zero, one, max, top-bit set, and arbitrary.
const LIMBS = [_]i64{ 0, 1, 2, -1, std.math.minInt(i64), std.math.maxInt(i64), 0x0123_4567_89AB_CDEF, @bitCast(@as(u64, 0xDEAD_BEEF_CAFE_BABE)) };

const samples: [64]U128 = blk: {
    var out: [64]U128 = undefined;
    for (LIMBS, 0..) |hi, i| {
        for (LIMBS, 0..) |lo, j| out[i * 8 + j] = a.fromLoHi_128_64x64(lo, hi);
    }
    break :blk out;
};

fn val(v: U128) s.BI {
    return v.v;
}

const MOD128: s.BI = @as(s.BI, 1) << 128;

fn mod128(x: s.BI) s.BI {
    return x % MOD128;
}

test "add_sub_mul_wrapMod2pow128" {
    for (samples) |x| {
        for (samples) |y| {
            const bx = val(x);
            const by = val(y);
            try t.expectEqual(mod128(bx + by), val(a.add_128_128x128(x.dw0(), x.dw1(), y.dw0(), y.dw1())));
            try t.expectEqual(mod128(bx + MOD128 - by), val(a.sub_128_128x128(x.dw0(), x.dw1(), y.dw0(), y.dw1())));
            try t.expectEqual(mod128(bx * by), val(a.mul_128_128x128(x.dw0(), x.dw1(), y.dw0(), y.dw1())));
        }
    }
}

test "bitwise_perLimb" {
    for (samples) |x| {
        for (samples) |y| {
            try t.expectEqual(val(x) & val(y), val(a.and_128_128x128(x.dw0(), x.dw1(), y.dw0(), y.dw1())));
            try t.expectEqual(val(x) | val(y), val(a.or_128_128x128(x.dw0(), x.dw1(), y.dw0(), y.dw1())));
        }
        try t.expectEqual(MOD128 - 1 - val(x), val(a.not_128_128(x.dw0(), x.dw1())));
    }
}

test "shifts_acrossAllBoundaries" {
    const counts = [_]i64{ 0, 1, 7, 31, 63, 64, 65, 100, 127 };
    for (samples) |x| {
        const bx = val(x);
        for (counts) |n| {
            const sh: u9 = @intCast(n);
            try t.expectEqual(mod128(bx << sh), val(a.shl_128_128(x.dw0(), x.dw1(), n)));
            try t.expectEqual(bx >> sh, val(a.shr_128_128(x.dw0(), x.dw1(), n)));
        }
    }
}

test "cmp_isUnsignedMinusOneZeroPlusOne" {
    for (samples) |x| {
        for (samples) |y| {
            const expected: i64 = switch (std.math.order(val(x), val(y))) {
                .lt => -1,
                .eq => 0,
                .gt => 1,
            };
            try t.expectEqual(expected, a.cmp_int_128x128(x.dw0(), x.dw1(), y.dw0(), y.dw1()));
        }
    }
    // Spot-check the sign boundary explicitly: 2^64 vs 1.
    try t.expectEqual(@as(i64, 1), a.cmp_int_128x128(0, 1, 1, 0));
    try t.expectEqual(@as(i64, -1), a.cmp_int_128x128(1, 0, 0, 1));
}

test "isZero_fromLoHi" {
    try t.expect(a.isZero_bool_128(0, 0));
    try t.expect(!a.isZero_bool_128(1, 0));
    try t.expect(!a.isZero_bool_128(0, 1));
    const v = a.fromLoHi_128_64x64(0xAAAA, 0xBBBB);
    try t.expectEqual(@as(i64, 0xAAAA), v.dw0());
    try t.expectEqual(@as(i64, 0xBBBB), v.dw1());
}

test "mul64x64_isExactFullWidth" {
    for (LIMBS) |x| {
        for (LIMBS) |y| {
            try t.expectEqual(s.ubig(x) * s.ubig(y), val(a.mul_128_64x64(x, y)));
        }
    }
}

test "subAbs_absoluteDifferenceAndSwapFlag" {
    for (samples) |x| {
        for (samples) |y| {
            const bx = val(x);
            const by = val(y);
            const d = subAbs_d128swap_128x128(x.dw0(), x.dw1(), y.dw0(), y.dw1());
            const abs_diff = if (bx >= by) bx - by else by - bx;
            try t.expectEqual(abs_diff, s.big128(d.diffDw0, d.diffDw1));
            try t.expectEqual(by > bx, d.swap);
        }
    }
}
