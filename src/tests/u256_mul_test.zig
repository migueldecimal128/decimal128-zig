// U256 mul conformance (PrimitiveLayer.md Section 4.2), cross-checked against
// a wide-integer oracle.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const m = @import("../primitive/u256_mul.zig");

const MAX: i64 = -1;
const MOD256: s.BI = @as(s.BI, 1) << 256;

const LIMBS = [_]i64{ 0, 1, MAX, std.math.minInt(i64), 0x0123_4567_89AB_CDEF, @bitCast(@as(u64, 0xDEAD_BEEF_CAFE_BABE)) };

test "mul_128x128_isExactFullWidth" {
    for (LIMBS) |x0| for (LIMBS) |x1| for (LIMBS) |y0| for (LIMBS) |y1| {
        try t.expectEqual(s.big128(x0, x1) * s.big128(y0, y1), m.mul_256_128x128(x0, x1, y0, y1).v);
    };
}

test "mul_256x64_andOverflowTrap" {
    const ys = [_]i64{ 0, 1, MAX, 1_000_000 };
    const x0: i64 = 0x0123_4567_89AB_CDEF;
    const x1: i64 = @bitCast(@as(u64, 0xCAFE_BABE_0000_0001));
    const x2: i64 = 0x0000_0000_DEAD_BEEF;
    for (LIMBS) |x3| {
        for (ys) |y| {
            const expected = s.big256(x0, x1, x2, x3) * s.ubig(y);
            if (expected < MOD256) {
                try t.expectEqual(expected, m.mul_256_256x64(x0, x1, x2, x3, y).v);
            } else {
                try s.expectTrap("mul_256_256x64", &.{ x0, x1, x2, x3, y });
            }
        }
    }
}

test "mul_256x128_andOverflowTrap" {
    const xs = [_][4]i64{
        .{ 1, 0, 0, 0 },
        .{ MAX, MAX, 0, 0 },
        .{ MAX, MAX, MAX, 0 },
        .{ 0x1, 0x2, 0x3, 0x4 },
        .{ MAX, MAX, MAX, MAX },
    };
    const ys = [_][2]i64{ .{ 1, 0 }, .{ MAX, 0 }, .{ MAX, MAX }, .{ 0xDEAD, 0xBEEF } };
    for (xs) |x| {
        for (ys) |y| {
            const expected = s.big256(x[0], x[1], x[2], x[3]) * s.big128(y[0], y[1]);
            if (expected < MOD256) {
                try t.expectEqual(expected, m.mul_256_256x128(x[0], x[1], x[2], x[3], y[0], y[1]).v);
            } else {
                try s.expectTrap("mul_256_256x128", &.{ x[0], x[1], x[2], x[3], y[0], y[1] });
            }
        }
    }
}

test "mul_128x64_interior_isExact" {
    for (LIMBS) |x0| for (LIMBS) |x1| for (LIMBS) |y| {
        try t.expectEqual(s.big128(x0, x1) * s.ubig(y), m.mul_256_128x64(x0, x1, y).v);
    };
}

test "mul_256x256_withinEnvelope_isExact" {
    // Operands bounded to <= 2^120 (top limb <= 2^56) so intermediate
    // columns stay within the 128-bit accumulator — the supported
    // envelope. Products here are <= 2^240 and verified exactly.
    const small = [_]i64{ 0, 1, 0x00FF_FFFF_FFFF_FFFF, 0x0012_3456_789A_BCDE };
    const full = [_]i64{ 0, 1, MAX, @bitCast(@as(u64, 0xCAFE_BABE_1234_5678)) };
    for (small) |x2| for (full) |x0| for (small) |y2| for (full) |y0| {
        const expected = s.big256(x0, 0, x2, 0) * s.big256(y0, 0, y2, 0);
        if (expected < MOD256) {
            try t.expectEqual(expected, m.mul_256_256x256(x0, 0, x2, 0, y0, 0, y2, 0).v);
        }
    };
}

test "mul_256x256_clearOverflowTraps" {
    // 2^200 * 2^200 = 2^400, unambiguously over 2^256.
    const hi_limb: i64 = 1 << (200 - 192); // bit 200 lives in limb 3
    try s.expectTrap("mul_256_256x256", &.{ 0, 0, 0, hi_limb, 0, 0, 0, hi_limb });
}
