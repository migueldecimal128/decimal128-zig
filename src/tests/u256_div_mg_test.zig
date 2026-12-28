// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Correctness sweep for the Möller–Granlund reciprocal divides that replaced
// Knuth Algorithm D. The oracle is the independent round-trip identity
// `q*y + r == x` with `0 <= r < y`, which uniquely determines (q, r) — so these
// checks need no reference divider. Covers all three production entry points:
//   - div_256_128_q128r128_mg   (≤128-bit-quotient divide hot path, Alg. 5 ×2)
//   - div_256_128_q256r128_mg   (full-quotient sqrt/D38 path, Alg. 5 loop)
//   - divRem_q256r64_256x64     (33–64-bit divisor arm, Alg. 4 ×4)

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const mg = @import("../primitive/u256_div_mg.zig");
const divRem_q256r64_256x64 = @import("../primitive/u256_divrem64.zig").divRem_q256r64_256x64;
const U256 = @import("../primitive/u256.zig").U256;
const U128 = @import("../primitive/u128.zig").U128;

// 10^34 — the divFnzFnz numerator scale for equal-length operands.
const P10_34: u128 = 10_000_000_000_000_000_000_000_000_000_000_000;

/// Deterministic class-N divide input: scaledNumerator = cx * 10^34 (U256),
/// divisor = cy (U128), cx, cy ∈ [10^33, 10^34) → ~34-digit quotient (< 2^128)
/// and cy > 2^96 (the common D128 divide shape).
fn makeCase(rng: *s.SplitMix64) struct { x: U256, y: u128 } {
    const lo33: u128 = 1_000_000_000_000_000_000_000_000_000_000_000; // 10^33
    const span = P10_34 - lo33;
    const cx = lo33 + rng.nextU128() % span;
    const cy = lo33 + rng.nextU128() % span;
    return .{ .x = U256{ .v = @as(u256, cx) * P10_34 }, .y = cy };
}

/// Round-trip oracle: q*y + r == x and r < y (y is 128-bit).
fn checkRoundTrip(x: U256, y: u128, q: s.BI, r: s.BI) !void {
    try t.expect(r < y);
    try t.expectEqual(@as(s.BI, x.v), q * y + r);
}

// MARK: - 2-step divide hot path (q ≤ 128 bits)

test "divHotPath_classN_randomized" {
    var rng = s.SplitMix64{ .state = 0x0D1F_0001 };
    var i: usize = 0;
    while (i < 50_000) : (i += 1) {
        const c = makeCase(&rng);
        const r = mg.div_256_128_q128r128_mg(c.x, U128{ .v = c.y });
        try checkRoundTrip(c.x, c.y, s.big128(r.quotDw0, r.quotDw1), s.big128(r.remDw0, r.remDw1));
    }
}

fn randomDivisor(rng: *s.SplitMix64) u128 {
    // Random, forced > 2^64, varied top-limb bit-length.
    const y_shift: u6 = @intCast(rng.range(0, 63));
    const y_hi = (@max(rng.next(), 1) >> y_shift) | 1;
    return (@as(u128, y_hi) << 64) | rng.next();
}

test "divHotPath_broadSweep" {
    var rng = s.SplitMix64{ .state = 0x0D1F_0002 };
    var checked: usize = 0;
    var i: usize = 0;
    while (i < 200_000) : (i += 1) {
        const y = randomDivisor(&rng);
        // Dividend: random 256-bit, varied size.
        const x_shift: u7 = @intCast(rng.range(0, 127));
        const x_lo = rng.nextU128();
        const x_hi = rng.nextU128() >> x_shift;
        const x = U256.from_hi_lo(x_hi, x_lo);
        // In-contract for the 2-step wrapper: x > 2^128 and quotient ≤ 128 bits (xHi < y).
        if (x_hi == 0 or x_hi >= y) continue;
        const r = mg.div_256_128_q128r128_mg(x, U128{ .v = y });
        try checkRoundTrip(x, y, s.big128(r.quotDw0, r.quotDw1), s.big128(r.remDw0, r.remDw1));
        checked += 1;
    }
    try t.expect(checked > 50_000);
}

// MARK: - Full-quotient path (q up to ~192 bits; sqrt / D38)

test "divFullQuotient_broadSweep" {
    var rng = s.SplitMix64{ .state = 0x0D1F_0003 };
    var checked: usize = 0;
    var i: usize = 0;
    while (i < 200_000) : (i += 1) {
        const y = randomDivisor(&rng);
        const x_lo = rng.nextU128();
        const x_hi = rng.nextU128();
        const x = U256.from_hi_lo(x_hi, x_lo);
        // General path contract: x > 2^128 and y > 2^64. Quotient may exceed 128 bits.
        if (x_hi == 0) continue;
        const r = mg.div_256_128_q256r128_mg(x, U128{ .v = y });
        try checkRoundTrip(x, y, s.big256(r.quotDw0, r.quotDw1, r.quotDw2, r.quotDw3), s.big128(r.remDw0, r.remDw1));
        checked += 1;
    }
    try t.expect(checked > 50_000);
}

// MARK: - 33–64-bit divisor arm (Alg. 4 ×4, via the canonical dispatcher)

test "div256by64_arm_broadSweep" {
    var rng = s.SplitMix64{ .state = 0x0D1F_0004 };
    var i: usize = 0;
    while (i < 200_000) : (i += 1) {
        // 33–64-bit divisor, not a power of two (so it reaches the M&G arm).
        var d0 = @max(rng.next(), 1);
        d0 |= @as(u64, 1) << 32; // ensure > 2^32
        if ((d0 & (d0 -% 1)) == 0) d0 |= 3; // avoid power of two
        const x = U256.from_hi_lo(rng.nextU128(), rng.nextU128());
        const r = divRem_q256r64_256x64(x.dw0(), x.dw1(), x.dw2(), x.dw3(), @bitCast(d0));
        try checkRoundTrip(x, d0, s.big256(r.quotDw0, r.quotDw1, r.quotDw2, r.quotDw3), s.ubig(r.remDw0));
    }
}
