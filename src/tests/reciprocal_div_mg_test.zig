// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// The Möller–Granlund DIV3BY2 step (divRem_q64r128_192x128x64_v_mg) against a
// wide-integer oracle, with half the inputs drawn just below the divisor, where
// the quotient estimate reaches 2^64 - 1. The step once computed its remainder
// as (n1:n0) - (q+1)*d, and q + 1 wrapped to 0 there (wrong D128 quotients
// whenever a quotient limb was all ones).

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const mg = @import("../primitive/reciprocal_div_mg.zig");

fn big(hi: u64, lo: u64) s.BI {
    return (@as(s.BI, hi) << 64) | lo;
}

/// One DIV3BY2 step on (n2:n1:n0) / (d1:d0), (n2:n1) < (d1:d0), d1's top bit set.
fn check(n2: u64, n1: u64, n0: u64, d1: u64, d0: u64) !void {
    const v = mg.vReciprocal_64_128_mg(@bitCast(d1), @bitCast(d0));
    const st = mg.divRem_q64r128_192x128x64_v_mg(@bitCast(n2), @bitCast(n1), @bitCast(n0), @bitCast(d1), @bitCast(d0), v);
    const num = (big(n2, n1) << 64) | n0;
    const d = big(d1, d0);
    try t.expectEqual(num / d, s.ubig(st.quotDw0));
    try t.expectEqual(num % d, big(@bitCast(st.remDw1), @bitCast(st.remDw0)));
}

test "div3by2NearTheTopAndRandom" {
    var rng = s.SplitMix64{ .state = 64 };
    var i: usize = 0;
    while (i < 200_000) : (i += 1) {
        const d1 = rng.next() | (@as(u64, 1) << 63);
        const d0 = rng.next();
        var n2: u64 = undefined;
        var n1: u64 = undefined;
        if (i % 2 == 0) {
            // (n2:n1) = d - 1 - small: the estimate lands on 2^64 - 1.
            const a = rng.next();
            const small = a >> @intCast(rng.next() % 64);
            const sub1 = @subWithOverflow(d0, small);
            n1 = sub1[0];
            n2 = d1 -% sub1[1];
            const sub2 = @subWithOverflow(n1, 1);
            n1 = sub2[0];
            n2 = n2 -% sub2[1];
        } else {
            n2 = rng.next() % d1;
            n1 = rng.next();
        }
        try check(n2, n1, rng.next(), d1, d0);
    }
    // The extreme: (n2:n1) = d - 1 and n0 = 2^64 - 1, quotient 2^64 - 1.
    const max = std.math.maxInt(u64);
    try check(max, max - 1, max, max, max);
    try check((@as(u64, 1) << 63) - 1, max, max, @as(u64, 1) << 63, 0); // (n2:n1) = d - 1
}
