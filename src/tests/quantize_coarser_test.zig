// quantize to a coarser quantum (d128_quantize_rnd_ctxnull's exact-division
// path, quantizeCoarser_ctxnull): the reciprocal table and divPow10Recip_128
// against exact u128 arithmetic, and the path against the general body, bit for
// bit with the same flags, in every direction but Round05Up, with and without a
// context. Ported from decimal128-c test_quantize_coarser.c / decimal128-go
// quantize_coarser_test.go.

const std = @import("std");
const t = std.testing;
const q = @import("../core/d128_logb_scaleb.zig");
const d = @import("../core/d128.zig");
const D128 = d.D128;
const U128 = @import("../primitive/u128.zig").U128;
const Round = @import("../core/round.zig").Round;
const Context = @import("../core/context.zig").Context;
const Flags = @import("../core/flags.zig").Flags;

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
    };
    var prng = std.Random.DefaultPrng.init(3);
    const rng = prng.random();
    var cases: usize = 0;
    for (0..300000) |_| {
        const n = rng.uintLessThan(u32, 35);
        var qx: i64 = rng.intRangeLessThan(i64, -40, 40);
        switch (rng.uintLessThan(u32, 8)) {
            0 => qx = -6176 + rng.intRangeLessThan(i64, 0, 40),
            1 => qx = 6111 - rng.intRangeLessThan(i64, 0, 40),
            else => {},
        }
        const qy = qx + rng.intRangeLessThan(i64, -3, 37);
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
        const x = D128.from_sign_qexp_coeff(rng.boolean(), qx, U128{ .v = coeff });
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
}
