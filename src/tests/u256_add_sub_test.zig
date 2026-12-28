// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// U256 add/sub/subAbs conformance (PrimitiveLayer.md Section 4.2),
// cross-checked against a wide-integer oracle. Trapping ops are checked both
// for the in-range result and for the overflow/underflow abort (a trap-probe
// run per trapping case).

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const a = @import("../primitive/u256_addsub.zig");
const U256 = @import("../primitive/u256.zig").U256;

const MAX: i64 = -1;
const BIT63: i64 = std.math.minInt(i64);
const MOD256: s.BI = @as(s.BI, 1) << 256;

const S = [_]U256{
    U256.new(0, 0, 0, 0),
    U256.new(1, 0, 0, 0),
    U256.new(MAX, 0, 0, 0),
    U256.new(MAX, MAX, 0, 0),
    U256.new(MAX, MAX, MAX, 0),
    U256.new(MAX, MAX, MAX, MAX),
    U256.new(0x0123_4567_89AB_CDEF, @bitCast(@as(u64, 0x89AB_CDEF_0123_4567)), @bitCast(@as(u64, 0xDEAD_BEEF_CAFE_BABE)), 1),
    U256.new(BIT63, BIT63, BIT63, BIT63),
};

test "add_256x256_andOverflowTrap" {
    for (S) |x| {
        for (S) |y| {
            const expected = @as(s.BI, x.v) + y.v;
            if (expected < MOD256) {
                try t.expectEqual(expected, a.add_256_256x256(x.dw0(), x.dw1(), x.dw2(), x.dw3(), y.dw0(), y.dw1(), y.dw2(), y.dw3()).v);
            } else {
                try s.expectTrap("add_256_256x256", &.{ x.dw0(), x.dw1(), x.dw2(), x.dw3(), y.dw0(), y.dw1(), y.dw2(), y.dw3() });
            }
        }
    }
}

test "add_256x128_andOverflowTrap" {
    for (S) |x| {
        for (S) |y| {
            const expected = @as(s.BI, x.v) + s.big128(y.dw0(), y.dw1());
            if (expected < MOD256) {
                try t.expectEqual(expected, a.add_256_256x128(x.dw0(), x.dw1(), x.dw2(), x.dw3(), y.dw0(), y.dw1()).v);
            } else {
                try s.expectTrap("add_256_256x128", &.{ x.dw0(), x.dw1(), x.dw2(), x.dw3(), y.dw0(), y.dw1() });
            }
        }
    }
}

test "add_256x64_andOverflowTrap" {
    const ys = [_]i64{ 0, 1, MAX, BIT63 };
    for (S) |x| {
        for (ys) |y| {
            const expected = @as(s.BI, x.v) + s.ubig(y);
            if (expected < MOD256) {
                try t.expectEqual(expected, a.add_256_256x64(x.dw0(), x.dw1(), x.dw2(), x.dw3(), y).v);
            } else {
                try s.expectTrap("add_256_256x64", &.{ x.dw0(), x.dw1(), x.dw2(), x.dw3(), y });
            }
        }
    }
}

test "add_128x128_neverOverflows" {
    for (S) |x| {
        for (S) |y| {
            const expected = s.big128(x.dw0(), x.dw1()) + s.big128(y.dw0(), y.dw1());
            try t.expectEqual(expected, a.add_256_128x128(x.dw0(), x.dw1(), y.dw0(), y.dw1()).v);
        }
    }
}

test "sub_256x256_andUnderflowTrap" {
    for (S) |x| {
        for (S) |y| {
            if (x.v >= y.v) {
                try t.expectEqual(x.v - y.v, a.sub_256_256x256(x.dw0(), x.dw1(), x.dw2(), x.dw3(), y.dw0(), y.dw1(), y.dw2(), y.dw3()).v);
            } else {
                try s.expectTrap("sub_256_256x256", &.{ x.dw0(), x.dw1(), x.dw2(), x.dw3(), y.dw0(), y.dw1(), y.dw2(), y.dw3() });
            }
        }
    }
}

test "subAbs_256x256_absAndSwap" {
    for (S) |x| {
        for (S) |y| {
            const d = a.subAbs_d256swap_256x256(x.dw0(), x.dw1(), x.dw2(), x.dw3(), y.dw0(), y.dw1(), y.dw2(), y.dw3());
            const abs_diff: s.BI = if (x.v >= y.v) x.v - y.v else y.v - x.v;
            try t.expectEqual(abs_diff, s.big256(d.diffDw0, d.diffDw1, d.diffDw2, d.diffDw3));
            try t.expectEqual(y.v > x.v, d.swap);
        }
    }
}

test "subAbs_256x128_absAndSwap" {
    for (S) |x| {
        for (S) |y| {
            const bx: s.BI = x.v;
            const by = s.big128(y.dw0(), y.dw1());
            const d = a.subAbs_d256swap_256x128(x.dw0(), x.dw1(), x.dw2(), x.dw3(), y.dw0(), y.dw1());
            const abs_diff = if (bx >= by) bx - by else by - bx;
            try t.expectEqual(abs_diff, s.big256(d.diffDw0, d.diffDw1, d.diffDw2, d.diffDw3));
            try t.expectEqual(by > bx, d.swap);
        }
    }
}
