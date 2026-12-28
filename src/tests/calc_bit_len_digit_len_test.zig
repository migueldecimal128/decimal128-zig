// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const c = @import("../primitive/calc_bit_len_digit_len.zig");
const a = @import("../primitive/u256_addsub.zig");
const m = @import("../primitive/u256_mul.zig");
const U256 = @import("../primitive/u256.zig").U256;

fn lo(x: u128) i64 {
    return @bitCast(@as(u64, @truncate(x)));
}

fn hi(x: u128) i64 {
    return @bitCast(@as(u64, @truncate(x >> 64)));
}

test "testCases" {
    const tcs = [_]struct { a: u128, expected: i64 }{
        .{ .a = 1, .expected = 1 },
        .{ .a = 99999999999999999999999999999999999999, .expected = 38 },
        .{ .a = 100000000000000000000000000000000000000, .expected = 39 },
        .{ .a = 100000000000000000000000000000000000001, .expected = 39 },
    };
    for (tcs) |tc| {
        try t.expectEqual(tc.expected, c.digitLen_int_128(lo(tc.a), hi(tc.a)));
    }
}

// Boundary sweep ported from decimal128-kotlin TestCalcDigitCount64:
// every power of 10 is tested at 10^k - 1, 10^k, and 10^k + 1, since the
// bitLen-based estimate is only ever off at a power-of-10 boundary.

test "boundarySweep128" {
    try t.expectEqual(@as(i64, 0), c.digitLen_int_128(0, 0));
    try t.expectEqual(@as(i64, 39), c.digitLen_int_128(-1, -1));

    var p: u128 = 1; // 10^k
    var k: i64 = 0;
    while (k <= 38) : (k += 1) {
        // for k == 0, 10^0 - 1 == 0, which has digitLen 0 == k
        try t.expectEqual(k, c.digitLen_int_128(lo(p - 1), hi(p - 1)));
        try t.expectEqual(k + 1, c.digitLen_int_128(lo(p), hi(p)));
        try t.expectEqual(k + 1, c.digitLen_int_128(lo(p + 1), hi(p + 1)));
        if (k < 38) p *= 10;
    }
}

test "boundarySweep256" {
    try t.expectEqual(@as(i64, 0), c.digitLen_int_256(0, 0, 0, 0));
    try t.expectEqual(@as(i64, 78), c.digitLen_int_256(-1, -1, -1, -1));

    // bitLen 129: (129 * 1233) >> 12 == 38, exercises the max(_, 39) clamp
    try t.expectEqual(@as(i64, 39), c.digitLen_int_256(0, 0, 1, 0));

    const one = U256.one();
    var p = one; // 10^k
    var k: i64 = 0;
    while (k <= 77) : (k += 1) {
        // for k == 0, 10^0 - 1 == 0, which has digitLen 0 == k
        const pm1 = a.sub_256_256x256(p.dw0(), p.dw1(), p.dw2(), p.dw3(), one.dw0(), one.dw1(), one.dw2(), one.dw3());
        const pp1 = a.add_256_256x64(p.dw0(), p.dw1(), p.dw2(), p.dw3(), 1);
        try t.expectEqual(k, c.digitLen_int_256(pm1.dw0(), pm1.dw1(), pm1.dw2(), pm1.dw3()));
        try t.expectEqual(k + 1, c.digitLen_int_256(p.dw0(), p.dw1(), p.dw2(), p.dw3()));
        try t.expectEqual(k + 1, c.digitLen_int_256(pp1.dw0(), pp1.dw1(), pp1.dw2(), pp1.dw3()));
        if (k < 77) p = m.mul_256_256x64(p.dw0(), p.dw1(), p.dw2(), p.dw3(), 10);
    }
}

fn decimalLen(x: s.BI) i64 {
    if (x == 0) return 0;
    var n: i64 = 0;
    var v = x;
    while (v != 0) : (v /= 10) n += 1;
    return n;
}

test "randomized128" {
    var rng = s.SplitMix64{ .state = 0x0128_D161_7E11 };
    var i: usize = 0;
    while (i < 10_000) : (i += 1) {
        const bit_len = rng.range(1, 128);
        const x = rng.nextU128() >> @intCast(128 - bit_len);
        try t.expectEqual(decimalLen(x), c.digitLen_int_128(lo(x), hi(x)));
    }
}

test "randomized256" {
    var rng = s.SplitMix64{ .state = 0x0256_D161_7E11 };
    var i: usize = 0;
    while (i < 2_000) : (i += 1) {
        const digit_len = rng.range(1, 77);
        var v: s.BI = @intCast(rng.range(1, 9));
        var j: i64 = 1;
        while (j < digit_len) : (j += 1) v = v * 10 + @as(s.BI, @intCast(rng.range(0, 9)));
        try t.expectEqual(digit_len, c.digitLen_int_256(s.limb(v, 0), s.limb(v, 1), s.limb(v, 2), s.limb(v, 3)));
    }
}

fn bitLen(x: s.BI) i64 {
    return 512 - @as(i64, @clz(x));
}

test "bitLen_and_digitLen_128" {
    const limbs = [_]i64{ 0, 1, -1, std.math.minInt(i64), 0x0123_4567_89AB_CDEF };
    for (limbs) |h| {
        for (limbs) |l| {
            const v = s.big128(l, h);
            try t.expectEqual(bitLen(v), c.bitLen_int_128(l, h));
            try t.expectEqual(decimalLen(v), c.digitLen_int_128(l, h));
        }
    }
}

test "bitLen_and_digitLen_256" {
    const mm: i64 = -1;
    const vals = [_][4]i64{
        .{ 0, 0, 0, 0 },
        .{ 1, 0, 0, 0 },
        .{ mm, mm, 0, 0 },
        .{ mm, mm, mm, 0 },
        .{ mm, mm, mm, mm },
        .{ 0x0123_4567_89AB_CDEF, 0xCAFE, 0xBEEF, 0x42 },
        .{ 0, 0, 1, 0 },
        .{ 0, 0, 0, 1 },
    };
    for (vals) |x| {
        const v = s.big256(x[0], x[1], x[2], x[3]);
        try t.expectEqual(bitLen(v), c.bitLen_int_256(x[0], x[1], x[2], x[3]));
        try t.expectEqual(decimalLen(v), c.digitLen_int_256(x[0], x[1], x[2], x[3]));
    }
}
