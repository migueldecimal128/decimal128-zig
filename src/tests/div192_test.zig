// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! divRem_q128r64_192x64 (PrimitiveLayer.md D54) against a native-u256 oracle,
//! and the one-word-divisor branch of u256DivRem_128 / u256DivResidue_128
//! against the old full-quotient path (u256DivRem128 + 128-bit residue) that
//! sqrt keeps.

const std = @import("std");
const U128 = @import("../primitive/u128.zig").U128;
const U256 = @import("../primitive/u256.zig").U256;
const divRem_q128r64_128x64 = @import("../primitive/u128_divrem.zig").divRem_q128r64_128x64;
const divRem_q128r64_192x64 = @import("../primitive/u128_divrem.zig").divRem_q128r64_192x64;
const div = @import("../primitive/u256_div.zig");
const residueFromRemainderDivisor_128 = @import("../primitive/residue.zig").residueFromRemainderDivisor_128;
const mulPow10_256_128 = @import("../primitive/mul_pow10.zig").mulPow10_256_128;
const pow10_128_dw0 = @import("../primitive/primitive_tables.zig").pow10_128_dw0;

const Rng = struct {
    s: u64,
    fn nextRand(self: *Rng) u64 {
        self.s ^= self.s << 13;
        self.s ^= self.s >> 7;
        self.s ^= self.s << 17;
        return self.s;
    }
};

fn big(x0: u64, x1: u64, x2: u64) u256 {
    return (@as(u256, x2) << 128) | (@as(u256, x1) << 64) | x0;
}

// Round-trip oracle: q*y + r == x and 0 <= r < y uniquely determine (q, r).
fn checkPrimitive(x0: u64, x1: u64, x2: u64, y: u64) !void {
    const qr = divRem_q128r64_192x64(@bitCast(x0), @bitCast(x1), @bitCast(x2), @bitCast(y));
    const q = big(@bitCast(qr.quotDw0), @bitCast(qr.quotDw1), 0);
    const r: u64 = @bitCast(qr.remDw0);
    if (q * y + r != big(x0, x1, x2) or r >= y) {
        std.debug.print("divRem_q128r64_192x64({x:0>16}:{x:0>16}:{x:0>16} / {x:0>16}) round-trip fails\n", .{ x2, x1, x0, y });
        return error.RoundTrip;
    }
}

// New one-word branch vs the old full-quotient path: identical q, r, residue.
fn checkDifferential(x0: u64, x1: u64, x2: u64, y: u64) !void {
    const x = U256{ .v = big(x0, x1, x2) };
    const d = U128{ .v = y };
    const old = div.u256DivRem128(x, d);
    const oldRes = residueFromRemainderDivisor_128(old.remDw0, old.remDw1, d.dw0(), d.dw1());
    const got = div.u256DivRem_128(x, d);
    if (got.quotDw0 != old.quotDw0 or got.quotDw1 != old.quotDw1 or old.quotDw2 != 0 or
        old.quotDw3 != 0 or got.remDw0 != old.remDw0 or got.remDw1 != old.remDw1)
    {
        std.debug.print("u256DivRem_128 differs from old path (y={x:0>16})\n", .{y});
        return error.Differential;
    }
    const gr = div.u256DivResidue_128(x, d);
    if (gr.quotDw0 != old.quotDw0 or gr.quotDw1 != old.quotDw1 or gr.residue != oldRes) {
        std.debug.print("u256DivResidue_128 differs from old path (y={x:0>16})\n", .{y});
        return error.Differential;
    }
}

// Random (x2, y) with x2 <u y, the primitive's precondition.
fn randCase(rng: *Rng) [4]u64 {
    const bits: u7 = @intCast(1 + rng.nextRand() % 64);
    var uy = rng.nextRand() >> @intCast(64 - bits);
    if (uy < 2) uy = 2;
    const x0 = rng.nextRand();
    const x1 = rng.nextRand();
    const x2 = rng.nextRand() % uy;
    return .{ x0, x1, x2, uy };
}

// Decimal digit count of the 128-bit value (c1:c0); 0 for zero.
fn digitLen(c0in: u64, c1in: u64) i64 {
    var c0 = c0in;
    var c1 = c1in;
    var n: i64 = 0;
    while (c0 != 0 or c1 != 0) {
        const qr = divRem_q128r64_128x64(@bitCast(c0), @bitCast(c1), 10);
        c0 = @bitCast(qr.quotDw0);
        c1 = @bitCast(qr.quotDw1);
        n += 1;
    }
    return n;
}

test "div192" {
    var rng = Rng{ .s = 0x0D54D54D54D54D54 };
    const m: u64 = std.math.maxInt(u64);
    const ys = [_]u64{ 1, 2, 3, 10, 0xFFFF, 0x10000, 0xFFFFFFFF, 0x100000000, 1 << 62, 1 << 63, m, 999999999999999999, 1000000000000000000 };
    const lows = [_][2]u64{ .{ 0, 0 }, .{ m, m }, .{ 1, 0 }, .{ m, 0 }, .{ 0, m } };
    for (ys) |y| {
        for ([_]u64{ 0, 1, y / 2, y - 1 }) |x2| {
            if (x2 >= y) continue;
            for (lows) |lo| {
                try checkPrimitive(lo[0], lo[1], x2, y);
                try checkDifferential(lo[0], lo[1], x2, y);
            }
        }
    }
    var i: usize = 0;
    while (i < 500000) : (i += 1) {
        const c = randCase(&rng);
        try checkPrimitive(c[0], c[1], c[2], c[3]);
        try checkDifferential(c[0], c[1], c[2], c[3]);
    }
    // The d128 divide's own inputs: a coefficient of dx digits scaled by 10^k
    // over every one-word divisor width dy (1..19 digits), k making the
    // quotient 34-35 digits (the WD scaled path).
    i = 0;
    while (i < 200000) : (i += 1) {
        const dy: i64 = @intCast(1 + rng.nextRand() % 19);
        const dx: i64 = @intCast(1 + rng.nextRand() % 34);
        const lo: u64 = @bitCast(pow10_128_dw0(dy - 1));
        const y = lo + rng.nextRand() % (@as(u64, @bitCast(pow10_128_dw0(dy))) - lo);
        var c0 = rng.nextRand();
        var c1 = rng.nextRand() >> 15;
        while (digitLen(c0, c1) > dx) {
            c0 = (c0 >> 3) | (c1 << 61);
            c1 = c1 >> 3;
        }
        if (c0 == 0 and c1 == 0) continue;
        const k = 34 - (digitLen(c0, c1) - dy);
        const x = mulPow10_256_128(@bitCast(c0), @bitCast(c1), k);
        if (x.dw3() != 0) {
            std.debug.print("scaled dividend exceeds 192 bits (dx={d} dy={d} k={d})\n", .{ dx, dy, k });
            return error.Width;
        }
        try checkDifferential(@bitCast(x.dw0()), @bitCast(x.dw1()), @bitCast(x.dw2()), y);
    }
}
