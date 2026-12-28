// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// quantize: the one-word entry d128_quantize_rnd_ctxnull and the out-of-line
// coarser-quantum path (quantizeCoarser_ctxnull) of d128_quantize_slow_rnd_ctxnull.
// The reciprocal tables and divPow10Recip_128 against exact u128 arithmetic, and
// the public quantize against the general body, bit for bit with the same flags,
// in every direction, with and without a context. Ported from decimal128-c
// test_quantize_coarser.c / decimal128-go quantize_coarser_test.go.

const std = @import("std");
const t = std.testing;
const q = @import("../core/d128_logb_scaleb.zig");
const d = @import("../core/d128.zig");
const D128 = d.D128;
const U128 = @import("../primitive/u128.zig").U128;
const Round = @import("../core/round.zig").Round;
const Context = @import("../core/context.zig").Context;
const Flags = @import("../core/flags.zig").Flags;
const pt = @import("../primitive/primitive_tables.zig");

fn pow10(k: usize) u128 {
    var p: u128 = 1;
    for (0..k) |_| p *= 10;
    return p;
}

fn split(c: u128) [2]u64 {
    return .{ @truncate(c), @truncate(c >> 64) };
}

test "recip10Table" {
    for (0..39) |k| {
        const want = std.math.maxInt(u128) / pow10(k);
        const got = (@as(u128, q.RECIP10_128[2 * k + 1]) << 64) | q.RECIP10_128[2 * k];
        try t.expectEqual(want, got);
    }
}

// m = ceil(2^(64+s) / 5^k) with its top bit set, and the one-word quotient
// ((c >> k) * m) >> 64 >> s = c / 10^k for k in [1, 19].
test "recip5Table" {
    var prng = std.Random.DefaultPrng.init(5);
    const rng = prng.random();
    for (1..20) |k| {
        const m = pt.recip5_64_m(@intCast(k));
        const sh: u7 = @intCast(pt.recip5_64_s(@intCast(k)));
        var five: u128 = 1;
        for (0..k) |_| five *= 5;
        const want = ((@as(u128, 1) << (64 + sh)) + five - 1) / five;
        try t.expectEqual(want, @as(u128, m));
        try t.expect(m >> 63 == 1);
        const p: u64 = @intCast(pow10(k));
        for (0..20000) |i| {
            var c = rng.int(u64) >> rng.int(u6);
            if (i % 4 == 1) c = (c / p * p) -% 1 else if (i % 4 == 2) c = c / p * p;
            if (i == 0) c = std.math.maxInt(u64);
            const qt: u64 = @truncate(((@as(u128, c >> @intCast(k)) * m) >> 64) >> sh);
            try t.expectEqual(c / p, qt);
        }
    }
}

fn checkDiv(c: u128, k: usize) !void {
    const w = split(c);
    const g = q.divPow10Recip_128(w[0], w[1], @intCast(k));
    const p = pow10(k);
    const gq = (@as(u128, g.q1) << 64) | g.q0;
    const gr = (@as(u128, g.r1) << 64) | g.r0;
    if (gq != c / p or gr != c % p) {
        std.debug.print("k={d} c={d}: got q={d} r={d}, want q={d} r={d}\n", .{ k, c, gq, gr, c / p, c % p });
        return error.TestUnexpectedResult;
    }
}

test "divPow10Recip128" {
    var prng = std.Random.DefaultPrng.init(1);
    const rng = prng.random();
    for (0..39) |k| {
        const p = pow10(k);
        for (0..20000) |_| {
            const c = rng.int(u128) >> rng.int(u7);
            try checkDiv(c, k);
            // on either side of a multiple of 10^k
            const m = (c / p) * p;
            if (m > 0) try checkDiv(m - 1, k);
            try checkDiv(m, k);
            try checkDiv(m + 1, k);
        }
        try checkDiv(std.math.maxInt(u128), k);
    }
}

test "quantizeCoarserMatchesGeneral" {
    const dirs = [_]Round{
        Round.ROUND_TIES_TO_EVEN,    Round.ROUND_TIES_TO_AWAY,    Round.ROUND_TOWARD_ZERO,
        Round.ROUND_TOWARD_POSITIVE, Round.ROUND_TOWARD_NEGATIVE, Round.ROUND_AWAY_FROM_ZERO,
        Round.ROUND_05_UP,
    };
    var prng = std.Random.DefaultPrng.init(3);
    const rng = prng.random();
    var cases: usize = 0;
    var coeff64Branch: usize = 0;
    for (0..400000) |_| {
        var n = rng.uintLessThan(u32, 35);
        var qx: i64 = rng.intRangeLessThan(i64, -40, 40);
        switch (rng.uintLessThan(u32, 8)) {
            0 => qx = -6176 + rng.intRangeLessThan(i64, 0, 40),
            1 => qx = 6111 - rng.intRangeLessThan(i64, 0, 40),
            else => {},
        }
        var qy = qx + rng.intRangeLessThan(i64, -3, 37);
        if (rng.boolean()) {
            // The one-word entry: up to 20 digits, |qy - qx| <= 20 (one past its
            // limit), and a third of the time y's quantum near -6143, on both
            // sides of its bound.
            n = rng.uintLessThan(u32, 21);
            qy = if (rng.uintLessThan(u32, 3) == 0) -6143 + rng.intRangeLessThan(i64, -4, 5) else rng.intRangeLessThan(i64, -40, 40);
            qx = qy + rng.intRangeLessThan(i64, -20, 21);
            if (qx < -6176 or qx > 6111) continue;
        }
        if (qy < -6176 or qy > 6111) continue;
        // 0 to 34 digits, with ties and runs of nines and zeros below the cut
        // made likely.
        var coeff: u128 = 0;
        for (0..n) |_| {
            const digit: u128 = switch (rng.uintLessThan(u32, 4)) {
                0 => 0,
                1 => 9,
                2 => 5,
                else => rng.uintLessThan(u32, 10),
            };
            coeff = coeff * 10 + digit;
        }
        if (rng.uintLessThan(u32, 8) == 0) {
            // The coarser path's one-word branch behind the entry: a coefficient
            // of 2^63 or more, d up to 19 (19 a third of the time), y's quantum
            // below -6143; exact, tie or random below the cut.
            const dd: usize = if (rng.uintLessThan(u32, 3) == 0) 19 else 1 + rng.uintLessThan(usize, 19);
            qy = -6157 + rng.intRangeLessThan(i64, 0, 14);
            qx = qy - @as(i64, @intCast(dd));
            const p: u64 = @intCast(pow10(dd));
            var c = rng.int(u64) | (@as(u64, 1) << 63);
            switch (rng.uintLessThan(u32, 3)) {
                0 => c = c - c % p,
                1 => c = (c - c % p) +% p / 2,
                else => {},
            }
            if (c < (@as(u64, 1) << 63)) c = std.math.maxInt(u64) - std.math.maxInt(u64) % p - 1;
            coeff = c;
        }
        const x = D128.from_sign_qexp_coeff(rng.boolean(), qx, U128{ .v = coeff });
        if (coeff >= (@as(u128, 1) << 63) and coeff < (@as(u128, 1) << 64) and qy < -6143 and qy - qx >= 1 and qy - qx <= 19) coeff64Branch += 1;
        const y = D128.from_sign_qexp_coeff(rng.boolean(), qy, U128{ .v = rng.uintLessThan(u32, 1000) });
        cases += 1;
        for (dirs) |rnd| {
            const got = q.d128_quantize_rnd_ctxnull(x, y, rnd, null);
            const want = q.d128_quantize_general_rnd_ctxnull(x, y, rnd, null);
            var fg = Flags.new();
            var fw = Flags.new();
            var cg = Context.make(rnd, &fg);
            var cw = Context.make(rnd, &fw);
            const gotC = q.d128_quantize_rnd_ctxnull(x, y, rnd, &cg);
            const wantC = q.d128_quantize_general_rnd_ctxnull(x, y, rnd, &cw);
            if (!d.d128_bitwiseEQ(got, want) or !d.d128_bitwiseEQ(gotC, wantC) or fg.bits != fw.bits) {
                std.debug.print("quantize(coeff {d} E{d}, E{d}, rnd {d}): got {x}:{x} / ctx {x}:{x} flags {d}, general {x}:{x} / ctx {x}:{x} flags {d}\n", .{ coeff, qx, qy, rnd.code, got.ubdHi64, got.ubdLo64, gotC.ubdHi64, gotC.ubdLo64, fg.bits, want.ubdHi64, want.ubdLo64, wantC.ubdHi64, wantC.ubdLo64, fw.bits });
                return error.TestUnexpectedResult;
            }
        }
    }
    try t.expect(cases > 200000);
    try t.expect(coeff64Branch > 20000);
}
