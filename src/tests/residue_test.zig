// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Residue conformance (D17): the (round << 1) | sticky encoding, and the
// single-discarded-digit map (0 -> EXACT, 1-4 -> LT_HALF, 5 -> HALF,
// 6-9 -> GT_HALF).

const std = @import("std");
const t = std.testing;
const r = @import("../primitive/residue.zig");

test "encodingValuesAreFrozen" {
    try t.expectEqual(@as(i64, 0), r.RESIDUE_EXACT);
    try t.expectEqual(@as(i64, 1), r.RESIDUE_LT_HALF);
    try t.expectEqual(@as(i64, 2), r.RESIDUE_HALF);
    try t.expectEqual(@as(i64, 3), r.RESIDUE_GT_HALF);
}

test "fromDecimalDigit_mapsEachDigit" {
    try t.expectEqual(r.RESIDUE_EXACT, r.residueFromDecimalDigit(0));
    try t.expectEqual(r.RESIDUE_LT_HALF, r.residueFromDecimalDigit(1));
    try t.expectEqual(r.RESIDUE_LT_HALF, r.residueFromDecimalDigit(4));
    try t.expectEqual(r.RESIDUE_HALF, r.residueFromDecimalDigit(5));
    try t.expectEqual(r.RESIDUE_GT_HALF, r.residueFromDecimalDigit(6));
    try t.expectEqual(r.RESIDUE_GT_HALF, r.residueFromDecimalDigit(9));
}
