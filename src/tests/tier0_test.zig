// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Tier-0 conformance (PrimitiveLayer.md Section 3.2). The cases deliberately
// exercise the sign boundary, where the unsigned contract diverges from a
// signed i64, since that divergence is the whole reason these ops are named.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const p = @import("../primitive/tier0.zig");

const MAX_U: i64 = -1; // 2^64 - 1, "-1" signed
const BIT63: i64 = std.math.minInt(i64); // 2^63, "min" signed

test "umulHi_matchesBigInteger" {
    const xs = [_]i64{ 0, 1, 2, 10, BIT63, MAX_U, 0x0123_4567_89AB_CDEF, @bitCast(@as(u64, 0xDEAD_BEEF_CAFE_BABE)) };
    for (xs) |a| {
        for (xs) |b| {
            try t.expectEqual((s.ubig(a) * s.ubig(b)) >> 64, s.ubig(p.umulHi_64_64x64(a, b)));
        }
    }
}

test "udiv_urem_unsignedSemantics" {
    // MAX_U / 2: signed division of -1 would give 0; unsigned must give 2^63 - 1.
    try t.expectEqual(@as(i64, 0x7FFF_FFFF_FFFF_FFFF), p.udiv_64_64x64(MAX_U, 2));
    try t.expectEqual(@as(i64, 1), p.urem_64_64x64(MAX_U, 2));
    // BIT63 (2^63) / 3.
    try t.expectEqual(s.ubig(BIT63) / 3, s.ubig(p.udiv_64_64x64(BIT63, 3)));
    try t.expectEqual(s.ubig(BIT63) % 3, s.ubig(p.urem_64_64x64(BIT63, 3)));
    try t.expectEqual(@as(i64, 0), p.udiv_64_64x64(5, 7));
    try t.expectEqual(@as(i64, 5), p.urem_64_64x64(5, 7));
}

test "ucmp_isMinusOneZeroPlusOne_acrossSignBoundary" {
    // Signed: BIT63 < 1. Unsigned: BIT63 (2^63) > 1.
    try t.expectEqual(@as(i64, 1), p.ucmp_int_64x64(BIT63, 1));
    try t.expectEqual(@as(i64, -1), p.ucmp_int_64x64(1, BIT63));
    try t.expectEqual(@as(i64, 0), p.ucmp_int_64x64(MAX_U, MAX_U));
    try t.expectEqual(@as(i64, 1), p.ucmp_int_64x64(MAX_U, 0)); // 2^64-1 > 0
    try t.expectEqual(@as(i64, -1), p.ucmp_int_64x64(0, 1));
}

test "clz_definedAtZeroAndBoundaries" {
    try t.expectEqual(@as(i64, 64), p.clz_int_64(0));
    try t.expectEqual(@as(i64, 0), p.clz_int_64(BIT63)); // top bit set
    try t.expectEqual(@as(i64, 0), p.clz_int_64(MAX_U));
    try t.expectEqual(@as(i64, 63), p.clz_int_64(1));
    try t.expectEqual(@as(i64, 56), p.clz_int_64(0xFF));
}

test "ushr_isLogicalNotArithmetic" {
    // Arithmetic >> on MAX_U (-1) stays -1; logical >>> must zero-fill.
    try t.expectEqual(@as(i64, 0x7FFF_FFFF_FFFF_FFFF), p.ushr_64_64(MAX_U, 1));
    try t.expectEqual(@as(i64, 1), p.ushr_64_64(MAX_U, 63));
    try t.expectEqual(MAX_U, p.ushr_64_64(MAX_U, 0));
    try t.expectEqual(@as(i64, 1), p.ushr_64_64(BIT63, 63));
}

test "hi32_lo32_splitDword" {
    const v: i64 = @bitCast(@as(u64, 0xDEAD_BEEF_CAFE_BABE));
    try t.expectEqual(@as(i64, 0x0000_0000_DEAD_BEEF), p.hi32_64(v));
    try t.expectEqual(@as(i64, 0x0000_0000_CAFE_BABE), p.lo32_64(v));
    // Reassembly round-trips.
    try t.expectEqual(v, (p.hi32_64(v) << 32) | p.lo32_64(v));
    try t.expectEqual(@as(i64, 0), p.hi32_64(0xCAFE_BABE & 0xFFFF_FFFF));
}
