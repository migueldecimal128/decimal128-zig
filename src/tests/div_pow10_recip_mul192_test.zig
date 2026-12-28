// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Vector test for divPow10_q128res_192_recipmul (DivPow10RecipMul192WorkOrder.md).
//
// The 3x3 kernel is a narrowed sibling of divPow10_q128res_256_recipmul: for a
// stripped dividend A = x>>(k-1) < 2^191 it uses a 192x192->384 comba (9 macs)
// where the 4x4 uses 16. Two oracles per case: the 4x4 256-kernel (PRIMARY —
// the 192 result must be BIT-IDENTICAL), and an exact wide-integer x/10^k,
// x%10^k. The dispatch gate (bitLen(x) <= 190 + pow10) is exercised separately
// against the Core routing.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const r = @import("../primitive/residue.zig");
const divPow10_q128res_192_recipmul = @import("../primitive/div_pow10_recipmul192.zig").divPow10_q128res_192_recipmul;
const divPow10_q128res_256_recipmul = @import("../primitive/div_pow10_recipmul256.zig").divPow10_q128res_256_recipmul;
const bitLen_int_256 = @import("../primitive/calc_bit_len_digit_len.zig").bitLen_int_256;
const div_256_pow10_q128res = @import("../core/div_pow10.zig").div_256_pow10_q128res;
const U256 = @import("../primitive/u256.zig").U256;
const expectedResidue = @import("div_pow10_recip_mul256_test.zig").expectedResidue;

const ONE: s.BI = 1;

/// x with A = x>>(k-1) < 2^191 (the 3x3 precondition).
fn aFits191(x: s.BI, k: i64) bool {
    return (x >> @intCast(k - 1)) < (ONE << 191);
}

fn toU256(x: s.BI) U256 {
    return U256.new(s.limb(x, 0), s.limb(x, 1), s.limb(x, 2), s.limb(x, 3));
}

/// Check the 3x3 kernel on x / 10^k against BOTH oracles.
fn check(x: s.BI, k: i64) !void {
    try t.expect(aFits191(x, k));
    const pow = s.ten(k);
    const g = divPow10_q128res_192_recipmul(s.limb(x, 0), s.limb(x, 1), s.limb(x, 2), s.limb(x, 3), k);
    // (1) exact oracle
    t.expectEqual(x / pow, s.big128(g.quotDw0, g.quotDw1)) catch |e| {
        std.debug.print("quot 10^{d} x={d}\n", .{ k, x });
        return e;
    };
    try t.expectEqual(expectedResidue(x % pow, pow), g.residue);
    // (2) PRIMARY: bit-identical to the 4x4 256-kernel
    const g256 = divPow10_q128res_256_recipmul(s.limb(x, 0), s.limb(x, 1), s.limb(x, 2), s.limb(x, 3), k);
    try t.expect(g.quotDw0 == g256.quotDw0 and g.quotDw1 == g256.quotDw1 and g.residue == g256.residue);
}

// xCap = the largest x in the kernel's valid domain: x < 2^256, quotient
// x/10^k < 2^128 (the q128res precondition), AND A = x>>(k-1) < 2^191 (the 3x3
// gate). maxQ is the matching quotient bound.
const Bounds = struct { max_q: s.BI, pow_k: s.BI, x_cap: s.BI };

fn bounds(k: i64) Bounds {
    const pow_k = s.ten(k);
    var x_cap: s.BI = (ONE << 256) - 1; // x < 2^256
    x_cap = @min(x_cap, (pow_k << 128) - 1); // quotient < 2^128
    x_cap = @min(x_cap, (ONE << @intCast(190 + k)) - 1); // A = x>>(k-1) < 2^191
    return .{ .max_q = @min((ONE << 128) - 1, x_cap / pow_k), .pow_k = pow_k, .x_cap = x_cap };
}

test "recipmul192_boundaryVectorsAllK" {
    // m·10^k + {0,1,half-1,half,half+1,10^k-1} for m in {0,1,2,3,maxQ/2,maxQ-1,
    // maxQ}: at large k the top of range lands A right below 2^191 (the worst
    // case for a 192-bit reciprocal) exactly on the residue transitions.
    var checked: usize = 0;
    var k: i64 = 1;
    while (k <= 77) : (k += 1) {
        const b = bounds(k);
        const half = b.pow_k >> 1;
        const ms = [_]s.BI{ 0, 1, 2, 3, b.max_q >> 1, b.max_q - 1, b.max_q };
        const offsets = [_]s.BI{ 0, 1, half - 1, half, half + 1, b.pow_k - 1 };
        for (ms) |m| {
            if (m > b.max_q) continue;
            for (offsets) |off| {
                const x = m * b.pow_k + off;
                if (x > b.x_cap or !aFits191(x, k)) continue;
                try check(x, k);
                checked += 1;
            }
        }
    }
    try t.expect(checked > 0);
}

test "recipmul192_randomSweepAllK" {
    var rng = s.SplitMix64{ .state = 0x0192_0192_0192_0192 };
    var checked: usize = 0;
    var k: i64 = 1;
    while (k <= 77) : (k += 1) {
        const b = bounds(k);
        var i: usize = 0;
        while (i < 300) : (i += 1) {
            // (a) q·10^k + r: hits every residue class, respects all bounds.
            const xa = rng.below(b.max_q + 1) * b.pow_k + rng.below(b.pow_k);
            if (xa <= b.x_cap and aFits191(xa, k)) {
                try check(xa, k);
                checked += 1;
            }
            // (b) a uniform x in [0, xCap] (A near 2^191 for large k)
            const xb = rng.below(b.x_cap + 1);
            if (aFits191(xb, k)) {
                try check(xb, k);
                checked += 1;
            }
        }
    }
    try t.expect(checked > 0);
}

// The dispatch gate: bitLen(x) <= 190 + pow10  <=>  A = x>>(pow10-1) < 2^191.
test "dispatch_gateEquivalence" {
    var rng = s.SplitMix64{ .state = 0x0DE7_0DE7_0DE7_0DE7 };
    var k: i64 = 1;
    while (k <= 77) : (k += 1) {
        var i: usize = 0;
        while (i < 500) : (i += 1) {
            const x = rng.below(ONE << 256);
            const bl = bitLen_int_256(s.limb(x, 0), s.limb(x, 1), s.limb(x, 2), s.limb(x, 3));
            try t.expectEqual(aFits191(x, k), bl <= 190 + k);
        }
    }
}

// The Core dispatcher (div_256_pow10_q128res) must be correct on both sides of
// the gate: 3x3 when A < 2^191, 4x4 otherwise. Inputs have x.hi != 0 (256-path)
// and straddle the A = 2^191 threshold where it is reachable (k >= ~28).
test "dispatch_correctBothBranches" {
    var rng = s.SplitMix64{ .state = 0x0C0F_FEE0_C0FF_EE00 };
    const two128 = ONE << 128;
    const two256m1 = (ONE << 256) - 1;
    var took192: usize = 0;
    var took256: usize = 0;
    var k: i64 = 1;
    while (k <= 77) : (k += 1) {
        const pow_k = s.ten(k);
        const max_q: s.BI = @min(two128 - 1, two256m1 / pow_k);
        var i: usize = 0;
        while (i < 400) : (i += 1) {
            const q = rng.below(max_q + 1);
            const rem = rng.below(pow_k);
            const x = q * pow_k + rem;
            if (x < two128 or x > two256m1) continue; // x.hi != 0, < 2^256
            const g = div_256_pow10_q128res(toU256(x), k);
            try t.expectEqual(q, s.big128(g.quotDw0, g.quotDw1));
            try t.expectEqual(expectedResidue(rem, pow_k), g.residue);
            if (aFits191(x, k)) took192 += 1 else took256 += 1;
        }
    }
    try t.expect(took192 > 0 and took256 > 0); // both branches genuinely exercised
}
