//! Floor square root of a u320 for the D48 sqrt (D48ZigPrototypeWorkOrder.md
//! Phase 6), replacing std.math.sqrt's bit-by-bit loop. Newton from above:
//! a ≥ 52-bit start from an f64 sqrt of the top bits, then s ← (s + R/s) / 2 with
//! the 320÷160 MG divide until s stops decreasing (≈ 3 divides for D48's
//! 95–96-digit radicands).

const std = @import("std");
const div320 = @import("u320_div_mg.zig");

pub fn isqrt_320(r: u320) u160 {
    const bits: u32 = 320 - @as(u32, @clz(r));
    if (bits <= 128) {
        return std.math.sqrt(@as(u128, @intCast(r)));
    }
    // Top 62–63 bits with an even shift, so sqrt(r) ≈ sqrt(t)·2^(shift/2).
    const shift: u32 = (bits - 62) & ~@as(u32, 1);
    const t: u64 = @intCast(r >> @intCast(shift));
    const f = @sqrt(@as(f64, @floatFromInt(t))); // < 2^32, relative error < 2^-52
    // sqrt(r) < sqrt(t + 1)·2^(shift/2); scale f by 2^20 and pad so the start
    // is never below the root (Newton from above needs that).
    const half = shift / 2; // >= 33
    const start: u64 = @intFromFloat(f * 1048576.0); // < 2^52
    var x: u320 = (@as(u320, start) + 4) << @intCast(half - 20);
    while (true) {
        const q = div320.divRem_320_160_mg(r, @intCast(x)).quot;
        const y = (x + q) >> 1;
        if (y >= x) break;
        x = y;
    }
    return @intCast(x);
}

// MARK: - Tests (oracle: std.math.sqrt)

const expectEqual = std.testing.expectEqual;

test "isqrt_320 vs std.math.sqrt" {
    var prng = std.Random.DefaultPrng.init(96);
    const rand = prng.random();
    for (0..20000) |i| {
        const bits = rand.intRangeAtMost(u16, 1, 319);
        const r: u320 = rand.int(u320) >> @intCast(320 - bits);
        try expectEqual(std.math.sqrt(r), isqrt_320(r));
        // Perfect squares and their neighbours.
        const s: u320 = rand.int(u160) >> @intCast(i % 160);
        const sq = s * s;
        try expectEqual(@as(u160, @intCast(s)), isqrt_320(sq));
        if (sq > 0) try expectEqual(@as(u160, @intCast(s - 1)), isqrt_320(sq - 1));
        try expectEqual(@as(u160, @intCast(s)), isqrt_320(sq + 2 * s));
    }
    const top: u320 = std.math.pow(u320, 10, 96) - 1;
    try expectEqual(std.math.sqrt(top), isqrt_320(top));
}
