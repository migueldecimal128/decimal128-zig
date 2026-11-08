//! 320 ÷ 160 division for the D48 divide (D48ZigPrototypeWorkOrder.md Phase 6),
//! replacing native u320 `/` + `%` (two bit-serial loops). Schoolbook over 64-bit
//! limbs in the shape of GMP's mpn_sbpi1_div_qr: normalize, then per quotient
//! limb one Möller–Granlund DIV3BY2 estimate on the top three remainder limbs,
//! a multiply-subtract of the divisor's remaining low limb, and at most one
//! add-back. A one-limb divisor takes the DIV2BY1 loop instead.

const std = @import("std");
const mg = @import("reciprocal_div_mg.zig");
const verify = @import("../verify.zig").verify;

pub const Quot320Rem160 = struct {
    quot: u320,
    rem: u160,
};

const U64_MAX: u64 = ~@as(u64, 0);

inline fn limb(x: anytype, i: usize) u64 {
    return @truncate(x >> @intCast(64 * i));
}

pub fn divRem_320_160_mg(x: u320, y: u160) Quot320Rem160 {
    verify(y != 0, "");
    const yBits: usize = 160 - @as(usize, @clz(y));
    const yLimbs: usize = (yBits + 63) / 64; // 1..3
    const shift: u6 = @intCast(64 * yLimbs - yBits); // leading zeros of the top limb
    const yn: u192 = @as(u192, y) << shift; // normalized: top limb's top bit set
    const xn: u384 = @as(u384, x) << shift;

    var u: [7]u64 = undefined; // u[6] = 0 guards the first step
    inline for (0..6) |i| u[i] = limb(xn, i);
    u[6] = 0;
    var q: [6]u64 = @splat(0);

    if (yLimbs == 1) {
        const d: u64 = limb(yn, 0);
        const v = mg.vReciprocal_64_64_mg(@bitCast(d));
        var r: u64 = 0;
        var i: usize = 6;
        while (i > 0) {
            i -= 1;
            const s = mg.divRem_q64r64_128x64x64_v_mg(@bitCast(r), @bitCast(u[i]), @bitCast(d), v);
            q[i] = @bitCast(s.quotDw0);
            r = @bitCast(s.remDw0);
        }
        return .{ .quot = assemble(q), .rem = @intCast(r >> shift) };
    }

    var d: [3]u64 = undefined;
    inline for (0..3) |i| d[i] = limb(yn, i);
    const n = yLimbs; // 2 or 3
    const d1 = d[n - 1];
    const d0 = d[n - 2];
    const v = mg.vReciprocal_64_128_mg(@bitCast(d1), @bitCast(d0));

    var j: usize = 7 - n; // quotient limbs q[0 .. 6-n]
    while (j > 0) {
        j -= 1;
        const n2 = u[j + n];
        const n1 = u[j + n - 1];
        var qj: u64 = undefined;
        if ((n2 == d1) and (n1 == d0)) {
            // DIV3BY2's precondition fails; the quotient limb is 2^64 − 1.
            qj = U64_MAX;
            var cy: u64 = 0;
            for (0..n) |i| {
                const p: u128 = @as(u128, qj) * d[i] + cy;
                const lo: u64 = @truncate(p);
                cy = @truncate(p >> 64);
                cy += @intFromBool(u[j + i] < lo);
                u[j + i] -%= lo;
            }
            u[j + n] -%= cy;
            verify(u[j + n] == 0, "");
        } else {
            const s = mg.divRem_q64r128_192x128x64_v_mg(@bitCast(n2), @bitCast(n1), @bitCast(u[j + n - 2]), @bitCast(d1), @bitCast(d0), v);
            qj = @bitCast(s.quotDw0);
            var r0: u64 = @bitCast(s.remDw0);
            var r1: u64 = @bitCast(s.remDw1);
            // Subtract qj · d[0 .. n-3] (one limb when n == 3) below the estimate.
            var cy: u64 = 0;
            for (0..n - 2) |i| {
                const p: u128 = @as(u128, qj) * d[i] + cy;
                const lo: u64 = @truncate(p);
                cy = @truncate(p >> 64);
                cy += @intFromBool(u[j + i] < lo);
                u[j + i] -%= lo;
            }
            const b0 = r0 < cy;
            r0 -%= cy;
            const b1 = r1 < @intFromBool(b0);
            r1 -%= @intFromBool(b0);
            u[j + n - 2] = r0;
            if (b1) {
                // qj was one too large: add the divisor back.
                var c: u64 = 0;
                for (0..n - 1) |i| {
                    const t: u128 = @as(u128, u[j + i]) + d[i] + c;
                    u[j + i] = @truncate(t);
                    c = @truncate(t >> 64);
                }
                r1 +%= d1 +% c;
                qj -%= 1;
            }
            u[j + n - 1] = r1;
            u[j + n] = 0;
        }
        q[j] = qj;
    }
    var rem: u192 = 0;
    for (0..n) |i| rem |= @as(u192, u[i]) << @intCast(64 * i);
    return .{ .quot = assemble(q), .rem = @intCast(rem >> shift) };
}

inline fn assemble(q: [6]u64) u320 {
    verify(q[5] == 0, ""); // x / y < 2^320
    var r: u320 = 0;
    inline for (0..5) |i| r |= @as(u320, q[i]) << (64 * i);
    return r;
}

// MARK: - Tests (oracle: native u320 `/` and `%`)

const expectEqual = std.testing.expectEqual;

fn check(x: u320, y: u160) !void {
    const got = divRem_320_160_mg(x, y);
    try expectEqual(x / y, got.quot);
    try expectEqual(@as(u160, @intCast(x % y)), got.rem);
}

test "divRem_320_160_mg vs native" {
    var prng = std.Random.DefaultPrng.init(160);
    const rand = prng.random();
    const ones = [_]u64{ 0, 1, U64_MAX, U64_MAX - 1, 1 << 63 };
    for (0..20000) |t| {
        const bits = rand.intRangeAtMost(u8, 1, 160);
        var y: u160 = rand.int(u160) >> @intCast(160 - @as(u16, bits));
        if (y == 0) y = 1;
        if (t % 4 == 1) y |= @as(u160, 1) << @intCast(bits - 1); // top bit of its limb set
        // Quotients with all-ones / boundary limbs drive the add-back and the
        // n2:n1 == d1:d0 paths.
        var qv: u320 = 0;
        for (0..5) |i| {
            const l: u64 = if (rand.boolean()) ones[rand.uintLessThan(usize, ones.len)] else rand.int(u64);
            qv |= @as(u320, l) << @intCast(64 * i);
        }
        const r: u160 = rand.uintLessThan(u160, y);
        const prod = @as(u640, qv) * y + r;
        if ((prod >> 320) == 0) try check(@intCast(prod), y);
        try check(rand.int(u320), y);
        try check(@as(u320, y) * (rand.int(u160) | 1), y); // exact
    }
    try check(~@as(u320, 0), ~@as(u160, 0));
    try check(~@as(u320, 0), 1);
    try check(0, 7);
}

// The add-back and the n2:n1 == d1:d0 paths need a three-limb divisor (129–160
// bits) and numerators random inputs reach with probability ~2^-63, so build them
// in normalized space: yn has its top bit set and `shift` zero low bits.
test "divRem_320_160_mg add-back and all-ones quotient limb" {
    var prng = std.Random.DefaultPrng.init(3);
    const rand = prng.random();
    for (0..20000) |t| {
        const bits = rand.intRangeAtMost(u16, 129, 160);
        const shift: u8 = @intCast(192 - bits);
        const lowMask: u192 = (@as(u192, 1) << shift) - 1;
        const yn: u192 = (rand.int(u192) | (@as(u192, 1) << 191)) & ~lowMask;
        const y: u160 = @intCast(yn >> shift);
        const top: u192 = yn & ~@as(u192, U64_MAX); // the two limbs DIV3BY2 sees
        var xn: u384 = undefined;
        if (t % 2 == 0) {
            // Exact multiple of the top limbs + a small tail: every estimate is
            // one too large once the low limb is subtracted.
            const q = rand.int(u128) >> @intCast(rand.uintLessThan(u8, 64));
            xn = @as(u384, q) * top + (rand.int(u64) & ~@as(u64, @truncate(lowMask)));
        } else {
            // Remainder = yn − ε (ε below the low limb) brought down one limb:
            // its top two limbs equal the divisor's.
            const eps: u192 = @as(u192, rand.int(u64) % @max(1, @as(u64, @truncate(yn)) >> @intCast(shift))) << shift;
            const below: u64 = rand.int(u64) & ~@as(u64, @truncate(lowMask));
            xn = ((@as(u384, yn - eps) << 64) | below) + @as(u384, rand.int(u64) & 0xff) * (@as(u384, yn) << 128);
        }
        xn &= ~@as(u384, lowMask);
        const xs = xn >> @as(u9, shift);
        if ((xs >> 320) != 0) continue;
        try check(@intCast(xs), y);
    }
}
