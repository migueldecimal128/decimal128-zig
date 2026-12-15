//! 320/160 division, for the U320 isqrt (nothing else in the library uses it now; the
//! D48 divide did). Schoolbook over 64-bit limbs in the
//! shape of GMP's mpn_sbpi1_div_qr: normalize, then per quotient limb one
//! Moller-Granlund DIV3BY2 estimate on the top three remainder limbs (ReciprocalDivMG),
//! a multiply-subtract of the divisor's remaining low limb, and at most one add-back. A
//! one-limb divisor takes the DIV2BY1 loop instead. When the top two remainder limbs
//! equal the divisor's, DIV3BY2's precondition fails and the quotient limb is 2^64 - 1.
//!
//! In Zig: this replaces native u320 / and % (two bit-serial loops).

const std = @import("std");
const mg = @import("reciprocal_div_mg.zig");
const verify = @import("../verify.zig").verify;
const demand = @import("../verify.zig").demand;
const u320m = @import("u320.zig");
const U192 = u320m.U192;
const U320 = u320m.U320;
const Quot320Rem160 = @import("quot320.zig").Quot320Rem160;

const U64_MAX: u64 = ~@as(u64, 0);

inline fn limb(x: anytype, i: usize) u64 {
    return @truncate(x >> @intCast(64 * i));
}

/// x / y and x mod y for a nonzero y < 2^160 (as a U192) and any x < 2^320.
pub fn divRem_320_160_mg(xIn: U320, yIn: U192) Quot320Rem160 {
    demand(!yIn.isZero(), "division by zero");
    verify((yIn.v >> 160) == 0, "divisor wider than 160 bits");
    const x: u320 = xIn.v;
    const y: u160 = @truncate(yIn.v);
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
        return Quot320Rem160.new(assemble_320(q), U192{ .v = r >> shift });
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
            var i: usize = 0;
            while (i < n) {
                const p: u128 = @as(u128, qj) * d[i] + cy;
                const lo: u64 = @truncate(p);
                cy = @truncate(p >> 64);
                cy += @intFromBool(u[j + i] < lo);
                u[j + i] -%= lo;
                i += 1;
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
            var i: usize = 0;
            while (i < n - 2) {
                const p: u128 = @as(u128, qj) * d[i] + cy;
                const lo: u64 = @truncate(p);
                cy = @truncate(p >> 64);
                cy += @intFromBool(u[j + i] < lo);
                u[j + i] -%= lo;
                i += 1;
            }
            const b0 = r0 < cy;
            r0 -%= cy;
            const b1 = r1 < @intFromBool(b0);
            r1 -%= @intFromBool(b0);
            u[j + n - 2] = r0;
            if (b1) {
                // qj was one too large: add the divisor back.
                var c: u64 = 0;
                i = 0;
                while (i < n - 1) {
                    const t: u128 = @as(u128, u[j + i]) + d[i] + c;
                    u[j + i] = @truncate(t);
                    c = @truncate(t >> 64);
                    i += 1;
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
    var i: usize = 0;
    while (i < n) {
        rem |= @as(u192, u[i]) << @intCast(64 * i);
        i += 1;
    }
    return Quot320Rem160.new(assemble_320(q), U192{ .v = rem >> shift });
}

inline fn assemble_320(q: [6]u64) U320 {
    verify(q[5] == 0, "quotient wider than 320 bits");
    var r: u320 = 0;
    inline for (0..5) |i| r |= @as(u320, q[i]) << (64 * i);
    return U320{ .v = r };
}
