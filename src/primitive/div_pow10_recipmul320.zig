//! Reciprocal-multiply x / 10^k for the D48 prototype (D48ZigPrototypeWorkOrder.md
//! Phase 6): 1 <= k <= 96, x < 10^96 (every D48 intermediate). A and M both fit
//! 320 bits for every k, so one 5×5-limb product serves every call site.
//! The 256-bit recipmul kernel one tier up: strip k−1 low bits (the 2^(k−1) factor
//! of 10^k), multiply by M = ceil(2^S / 5^k), take P >> S = 2q + roundBit, and
//! classify the residue from the product bits. Tables:
//! div_pow10_recipmul320_tables.zig (generated, self-verified).

const std = @import("std");
const residue = @import("residue.zig");
const Quot320Residue = @import("u320_native.zig").Quot320Residue;
const Residue = residue.Residue;
const tables = @import("div_pow10_recipmul320_tables.zig");
const verify = @import("../verify.zig").verify;

/// Full 320×320 → 640-bit product, schoolbook on 64-bit limbs.
pub inline fn mulWide_320(a: u320, b: u320) u640 {
    var al: [5]u64 = undefined;
    var bl: [5]u64 = undefined;
    inline for (0..5) |i| {
        al[i] = @truncate(a >> (64 * i));
        bl[i] = @truncate(b >> (64 * i));
    }
    var r: [10]u64 = @splat(0);
    inline for (0..5) |i| {
        var carry: u64 = 0;
        inline for (0..5) |j| {
            const t: u128 = @as(u128, al[i]) * bl[j] + r[i + j] + carry;
            r[i + j] = @truncate(t);
            carry = @truncate(t >> 64);
        }
        r[i + 5] = carry;
    }
    var p: u640 = 0;
    inline for (0..10) |i| {
        p |= @as(u640, r[i]) << (64 * i);
    }
    return p;
}

pub fn divPow10_q320res_320_recipmul(x: u320, k: i64) Quot320Residue {
    verify((k >= 1) and (k <= 96), "");
    verify(x < comptime std.math.pow(u320, 10, 96), "");
    const m: u320 = tables.RMP10_320_M[@intCast(k)];
    const s: u10 = @intCast(tables.RMP10_320_S[@intCast(k)]);

    const sh: u9 = @intCast(k - 1);
    const a: u320 = x >> sh;
    const alfaMask: u320 = (@as(u320, 1) << sh) - 1;
    const stickyAlfa = (x & alfaMask) != 0;

    const p = mulWide_320(a, m);
    const quotPlusRound: u640 = p >> s;
    const roundBit = (quotPlusRound & 1) != 0;
    const sMask: u640 = (@as(u640, 1) << s) - 1;
    const stickyBeta = (p & sMask) >= m;
    const sticky = stickyAlfa or stickyBeta;

    const res: Residue = if (roundBit and sticky)
        residue.RESIDUE_GT_HALF
    else if (roundBit)
        residue.RESIDUE_HALF
    else if (sticky)
        residue.RESIDUE_LT_HALF
    else
        residue.RESIDUE_EXACT;
    return .{ .quot = @intCast(quotPlusRound >> 1), .residue = res };
}

// MARK: - Tests (oracle: native u320 `/` and `%`)

const expectEqual = std.testing.expectEqual;

fn pow10(k: u32) u320 {
    return std.math.pow(u320, 10, k);
}

fn check(x: u320, k: i64) !void {
    const d = pow10(@intCast(k));
    const got = divPow10_q320res_320_recipmul(x, k);
    const r = x % d;
    const want: Residue = if (r == 0)
        residue.RESIDUE_EXACT
    else if (2 * r < d)
        residue.RESIDUE_LT_HALF
    else if (2 * r == d)
        residue.RESIDUE_HALF
    else
        residue.RESIDUE_GT_HALF;
    try expectEqual(x / d, got.quot);
    try expectEqual(want, got.residue);
}

test "mulWide_320 matches native" {
    var prng = std.Random.DefaultPrng.init(640);
    const rand = prng.random();
    for (0..2000) |_| {
        const a = rand.int(u320);
        const b = rand.int(u320);
        try expectEqual(@as(u640, a) * @as(u640, b), mulWide_320(a, b));
    }
}

test "divPow10_q320res_320_recipmul vs native division" {
    var prng = std.Random.DefaultPrng.init(320);
    const rand = prng.random();
    var k: i64 = 1;
    while (k <= 96) : (k += 1) {
        const d = pow10(@intCast(k));
        const xMax = pow10(96) - 1;
        for ([_]u320{ 0, 1, d - 1, d, d + 1, d / 2, d / 2 + 1, xMax, xMax - 1, xMax - d / 2 }) |x| {
            if (x <= xMax) try check(x, k);
        }
        for (0..400) |_| {
            const q = rand.uintLessThan(u320, pow10(@intCast(96 - k)));
            try check(q * d, k);
            try check(q * d + d / 2, k);
            try check(q * d + d / 2 - 1, k);
            try check(q * d + d - 1, k);
            try check(rand.uintLessThan(u320, xMax + 1), k);
        }
    }
}
