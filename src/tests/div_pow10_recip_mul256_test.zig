// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Vector test for divPow10_q128res_256_recipmul: quotient and residue of
// x / 10^k against an exact wide-integer oracle, over boundary vectors and a
// deterministic random sweep, for k = 1..77.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const r = @import("../primitive/residue.zig");
const divPow10_q128res_256_recipmul = @import("../primitive/div_pow10_recipmul256.zig").divPow10_q128res_256_recipmul;

pub fn expectedResidue(rem: s.BI, pow: s.BI) r.Residue {
    if (rem == 0) return r.RESIDUE_EXACT;
    const c = std.math.order(rem << 1, pow);
    return switch (c) {
        .lt => r.RESIDUE_LT_HALF,
        .eq => r.RESIDUE_HALF,
        .gt => r.RESIDUE_GT_HALF,
    };
}

/// Run the kernel on `x / 10^k`, check quotient + residue against the oracle.
fn check(x: s.BI, k: i64) !void {
    const pow = s.ten(k);
    const g = divPow10_q128res_256_recipmul(s.limb(x, 0), s.limb(x, 1), s.limb(x, 2), s.limb(x, 3), k);
    t.expectEqual(x / pow, s.big128(g.quotDw0, g.quotDw1)) catch |e| {
        std.debug.print("quot 10^{d} x={d}\n", .{ k, x });
        return e;
    };
    try t.expectEqual(expectedResidue(x % pow, pow), g.residue);
}

const ONE: s.BI = 1;
const X_HI_CAP: s.BI = (ONE << 256) - 1;

// The largest quotient at this k: must be < 2^128 AND keep x = q·10^k+r below 2^256.
fn maxQ(k: i64) s.BI {
    return @min(X_HI_CAP / s.ten(k), (ONE << 128) - 1);
}

test "recipmul256_boundaryVectorsAllK" {
    // m·10^k + {0, 1, half-1, half, half+1, 10^k-1} for m in {0, 1, 2, 3,
    // maxQ/2, maxQ-1, maxQ}: maxQ is the largest quotient keeping x < 2^256
    // and < 2^128, so the top-of-range cases land exactly on the residue
    // transitions (the worst case for reciprocal exactness).
    var checked: usize = 0;
    var k: i64 = 1;
    while (k <= 77) : (k += 1) {
        const mq = maxQ(k);
        const pow_k = s.ten(k);
        const half = pow_k >> 1;
        const ms = [_]s.BI{ 0, 1, 2, 3, mq >> 1, mq - 1, mq };
        const offsets = [_]s.BI{ 0, 1, half - 1, half, half + 1, pow_k - 1 };
        for (ms) |m| {
            if (m > mq) continue;
            for (offsets) |off| {
                const x = m * pow_k + off;
                if (x > X_HI_CAP) continue; // keep x < 2^256
                try check(x, k);
                checked += 1;
            }
        }
    }
    try t.expect(checked > 0);
}

test "recipmul256_randomSweepAllK" {
    var rng = s.SplitMix64{ .state = 0x1234_5678_9ABC_DEF0 };
    var checked: usize = 0;
    var k: i64 = 1;
    while (k <= 77) : (k += 1) {
        const pow_k = s.ten(k);
        const mq_excl = maxQ(k) + 1;
        // x_hi for the 256-path regime: min(2^256-1, 10^k·2^128 - 1)
        const x_hi_k: s.BI = @min(pow_k * (ONE << 128) - 1, X_HI_CAP);
        var i: usize = 0;
        while (i < 300) : (i += 1) {
            // (a) q·10^k + r: guarantees the constraints and hits every residue.
            const xa = rng.below(mq_excl) * pow_k + rng.below(pow_k);
            if (xa <= X_HI_CAP) {
                try check(xa, k);
                checked += 1;
            }
            // (b) a uniform full-range x (exercises hi != 0, the 256-path)
            try check(rng.below(x_hi_k + 1), k);
            checked += 1;
        }
    }
    try t.expect(checked > 0);
}
