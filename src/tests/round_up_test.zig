// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const r = @import("../primitive/residue.zig");
const round = @import("../core/round.zig");
const Round = round.Round;

const TC = struct {
    rounding: Round,
    residue: r.Residue,
    lsdw: i64,
    sign: bool,
    expected_round_up: bool,
};

const rounding_cases = [_]TC{
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_HALF, .lsdw = 0, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_HALF, .lsdw = 2, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_HALF, .lsdw = 5, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_HALF, .lsdw = 7, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_LT_HALF, .lsdw = 4, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_LT_HALF, .lsdw = 6, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_LT_HALF, .lsdw = 9, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_LT_HALF, .lsdw = 1, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_GT_HALF, .lsdw = 0, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_GT_HALF, .lsdw = 2, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_GT_HALF, .lsdw = 9, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_GT_HALF, .lsdw = 1, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_EXACT, .lsdw = 4, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_EXACT, .lsdw = 6, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_EXACT, .lsdw = 1, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_EVEN, .residue = r.RESIDUE_EXACT, .lsdw = 3, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_HALF, .lsdw = 8, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_HALF, .lsdw = 0, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_HALF, .lsdw = 7, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_HALF, .lsdw = 9, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_LT_HALF, .lsdw = 2, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_LT_HALF, .lsdw = 4, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_LT_HALF, .lsdw = 1, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_LT_HALF, .lsdw = 3, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_GT_HALF, .lsdw = 6, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_GT_HALF, .lsdw = 8, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_GT_HALF, .lsdw = 1, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_GT_HALF, .lsdw = 3, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_EXACT, .lsdw = 2, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_EXACT, .lsdw = 4, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_EXACT, .lsdw = 3, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TIES_TO_AWAY, .residue = r.RESIDUE_EXACT, .lsdw = 5, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_HALF, .lsdw = 6, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_HALF, .lsdw = 8, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_HALF, .lsdw = 9, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_HALF, .lsdw = 1, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_LT_HALF, .lsdw = 0, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_LT_HALF, .lsdw = 2, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_LT_HALF, .lsdw = 3, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_LT_HALF, .lsdw = 5, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_GT_HALF, .lsdw = 4, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_GT_HALF, .lsdw = 6, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_GT_HALF, .lsdw = 3, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_GT_HALF, .lsdw = 5, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_EXACT, .lsdw = 8, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_EXACT, .lsdw = 0, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_EXACT, .lsdw = 5, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_ZERO, .residue = r.RESIDUE_EXACT, .lsdw = 7, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_HALF, .lsdw = 2, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_HALF, .lsdw = 4, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_HALF, .lsdw = 1, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_HALF, .lsdw = 3, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_LT_HALF, .lsdw = 6, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_LT_HALF, .lsdw = 8, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_LT_HALF, .lsdw = 5, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_LT_HALF, .lsdw = 7, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_GT_HALF, .lsdw = 0, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_GT_HALF, .lsdw = 0, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_GT_HALF, .lsdw = 5, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_GT_HALF, .lsdw = 7, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_EXACT, .lsdw = 0, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_EXACT, .lsdw = 0, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_EXACT, .lsdw = 7, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_POSITIVE, .residue = r.RESIDUE_EXACT, .lsdw = 9, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_HALF, .lsdw = 0, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_HALF, .lsdw = 0, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_HALF, .lsdw = 3, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_HALF, .lsdw = 5, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_LT_HALF, .lsdw = 0, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_LT_HALF, .lsdw = 0, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_LT_HALF, .lsdw = 7, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_LT_HALF, .lsdw = 9, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_GT_HALF, .lsdw = 0, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_GT_HALF, .lsdw = 0, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_GT_HALF, .lsdw = 7, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_GT_HALF, .lsdw = 9, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_EXACT, .lsdw = 0, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_EXACT, .lsdw = 0, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_EXACT, .lsdw = 9, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_TOWARD_NEGATIVE, .residue = r.RESIDUE_EXACT, .lsdw = 1, .sign = true, .expected_round_up = false },
    // roundAwayFromZero (GDAS round-up): up on any nonzero residue, either sign
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_LT_HALF, .lsdw = 0, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_LT_HALF, .lsdw = 3, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_LT_HALF, .lsdw = 5, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_LT_HALF, .lsdw = 8, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_HALF, .lsdw = 0, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_HALF, .lsdw = 3, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_HALF, .lsdw = 5, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_HALF, .lsdw = 8, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_GT_HALF, .lsdw = 0, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_GT_HALF, .lsdw = 3, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_GT_HALF, .lsdw = 5, .sign = false, .expected_round_up = true },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_GT_HALF, .lsdw = 8, .sign = true, .expected_round_up = true },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_EXACT, .lsdw = 0, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_EXACT, .lsdw = 3, .sign = true, .expected_round_up = false },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_EXACT, .lsdw = 5, .sign = false, .expected_round_up = false },
    .{ .rounding = Round.ROUND_AWAY_FROM_ZERO, .residue = r.RESIDUE_EXACT, .lsdw = 8, .sign = true, .expected_round_up = false },
};

test "ulpBiasCase" {
    for (rounding_cases) |tc| {
        const is_odd = (tc.lsdw & 1) != 0;
        t.expectEqual(tc.expected_round_up, round.needsRoundUp(tc.rounding, tc.sign, is_odd, tc.residue)) catch |e| {
            std.debug.print("{d} residue {d} sign:{} lsb:{d}\n", .{ tc.rounding.code, tc.residue, tc.sign, tc.lsdw });
            return e;
        };
    }
}
