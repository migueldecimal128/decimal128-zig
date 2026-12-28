// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const r = @import("../primitive/residue.zig");
const U128 = @import("../primitive/u128.zig").U128;
const Round = @import("../core/round.zig").Round;
const fin = @import("../core/finalize.zig");
const pr = @import("../core/d128_print.zig");
const D128 = @import("../core/d128.zig").D128;

fn raw(x: D128, buf: []u8) []const u8 {
    const n = pr.d128_format(x, pr.FORMAT_COEFFICIENT_QEXP, buf);
    return buf[0..@intCast(n)];
}

const TC = struct {
    tag: []const u8,
    sign: bool,
    q_exp_in: i64,
    coeff_in: u128,
    residue_in: r.Residue,
    rounding: Round,
    expected: []const u8,
};

const tcs = [_]TC{
    .{ .tag = "zero", .sign = false, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "0E+0" },
    .{ .tag = "neg_zero", .sign = true, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "-0E+0" },
    .{ .tag = "one_e1", .sign = false, .q_exp_in = 1, .coeff_in = 1, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1E+1" },
    .{ .tag = "neg_two_em2", .sign = true, .q_exp_in = -2, .coeff_in = 2, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "-2E-2" },
    .{ .tag = "max34_digits", .sign = false, .q_exp_in = 0, .coeff_in = 1234567890123456789012345678901234, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1234567890123456789012345678901234E+0" },
    .{ .tag = "qExp_at_eMax", .sign = false, .q_exp_in = 6111, .coeff_in = 1, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1E+6111" },
    .{ .tag = "qExp_at_qTiny", .sign = false, .q_exp_in = -6176, .coeff_in = 1, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1E-6176" },
    .{ .tag = "zero_lthalf_tte", .sign = false, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_LT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "0E+0" },
    .{ .tag = "zero_half_tte", .sign = false, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "0E+0" },
    .{ .tag = "zero_gthalf_tte", .sign = false, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1E+0" },
    .{ .tag = "zero_lthalf_tta", .sign = false, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_LT_HALF, .rounding = Round.ROUND_TIES_TO_AWAY, .expected = "0E+0" },
    .{ .tag = "zero_half_tta", .sign = false, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_HALF, .rounding = Round.ROUND_TIES_TO_AWAY, .expected = "1E+0" },
    .{ .tag = "zero_gthalf_tta", .sign = false, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TIES_TO_AWAY, .expected = "1E+0" },
    .{ .tag = "zero_lthalf_tz", .sign = false, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_LT_HALF, .rounding = Round.ROUND_TOWARD_ZERO, .expected = "0E+0" },
    .{ .tag = "zero_half_tz", .sign = false, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_HALF, .rounding = Round.ROUND_TOWARD_ZERO, .expected = "0E+0" },
    .{ .tag = "zero_gthalf_tz", .sign = false, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TOWARD_ZERO, .expected = "0E+0" },
    .{ .tag = "zero_lthalf_tp_pos", .sign = false, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_LT_HALF, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "1E+0" },
    .{ .tag = "zero_half_tp_pos", .sign = false, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_HALF, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "1E+0" },
    .{ .tag = "zero_gthalf_tp_pos", .sign = false, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "1E+0" },
    .{ .tag = "zero_lthalf_tp_neg", .sign = true, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_LT_HALF, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "-0E+0" },
    .{ .tag = "zero_half_tp_neg", .sign = true, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_HALF, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "-0E+0" },
    .{ .tag = "zero_gthalf_tp_neg", .sign = true, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "-0E+0" },
    .{ .tag = "zero_lthalf_tn_neg", .sign = true, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_LT_HALF, .rounding = Round.ROUND_TOWARD_NEGATIVE, .expected = "-1E+0" },
    .{ .tag = "zero_gthalf_tn_neg", .sign = true, .q_exp_in = 0, .coeff_in = 0, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TOWARD_NEGATIVE, .expected = "-1E+0" },
    .{ .tag = "zero_qexp_pos", .sign = false, .q_exp_in = 5, .coeff_in = 0, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "0E+5" },
    .{ .tag = "zero_qexp_neg", .sign = false, .q_exp_in = -5, .coeff_in = 0, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "0E-5" },
    .{ .tag = "c2_lthalf_tte", .sign = false, .q_exp_in = 0, .coeff_in = 2, .residue_in = r.RESIDUE_LT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "2E+0" },
    .{ .tag = "c2_half_tte", .sign = false, .q_exp_in = 0, .coeff_in = 2, .residue_in = r.RESIDUE_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "2E+0" },
    .{ .tag = "c2_gthalf_tte", .sign = false, .q_exp_in = 0, .coeff_in = 2, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "3E+0" },
    .{ .tag = "c3_lthalf_tte", .sign = false, .q_exp_in = 0, .coeff_in = 3, .residue_in = r.RESIDUE_LT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "3E+0" },
    .{ .tag = "c3_half_tte", .sign = false, .q_exp_in = 0, .coeff_in = 3, .residue_in = r.RESIDUE_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "4E+0" },
    .{ .tag = "c3_gthalf_tte", .sign = false, .q_exp_in = 0, .coeff_in = 3, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "4E+0" },
    .{ .tag = "c2_half_tta", .sign = false, .q_exp_in = 0, .coeff_in = 2, .residue_in = r.RESIDUE_HALF, .rounding = Round.ROUND_TIES_TO_AWAY, .expected = "3E+0" },
    .{ .tag = "c3_gthalf_tz", .sign = false, .q_exp_in = 0, .coeff_in = 3, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TOWARD_ZERO, .expected = "3E+0" },
    .{ .tag = "trunc_half_even", .sign = false, .q_exp_in = 0, .coeff_in = 12345678901234567890123456789012345, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1234567890123456789012345678901234E+1" },
    .{ .tag = "trunc_half_odd", .sign = false, .q_exp_in = 0, .coeff_in = 12345678901234567890123456789012355, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1234567890123456789012345678901236E+1" },
    .{ .tag = "trunc_lthalf", .sign = false, .q_exp_in = 0, .coeff_in = 12345678901234567890123456789012341, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1234567890123456789012345678901234E+1" },
    .{ .tag = "trunc_gthalf", .sign = false, .q_exp_in = 0, .coeff_in = 12345678901234567890123456789012347, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1234567890123456789012345678901235E+1" },
    .{ .tag = "trunc_merge_inbound", .sign = false, .q_exp_in = 0, .coeff_in = 12345678901234567890123456789012340, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1234567890123456789012345678901234E+1" },
    .{ .tag = "trunc_merge_half_half", .sign = false, .q_exp_in = 0, .coeff_in = 12345678901234567890123456789012345, .residue_in = r.RESIDUE_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1234567890123456789012345678901235E+1" },
    .{ .tag = "trunc_half_even_tta", .sign = false, .q_exp_in = 0, .coeff_in = 12345678901234567890123456789012345, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_AWAY, .expected = "1234567890123456789012345678901235E+1" },
    .{ .tag = "rollover_gthalf", .sign = false, .q_exp_in = 0, .coeff_in = 9999999999999999999999999999999999, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000000E+1" },
    .{ .tag = "rollover_half", .sign = false, .q_exp_in = 0, .coeff_in = 9999999999999999999999999999999999, .residue_in = r.RESIDUE_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000000E+1" },
    .{ .tag = "rollover_via_trunc", .sign = false, .q_exp_in = 0, .coeff_in = 99999999999999999999999999999999999, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000000E+2" },
    .{ .tag = "no_rollover_lthalf", .sign = false, .q_exp_in = 0, .coeff_in = 9999999999999999999999999999999999, .residue_in = r.RESIDUE_LT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "9999999999999999999999999999999999E+0" },
    .{ .tag = "clamp_3digit", .sign = false, .q_exp_in = 6113, .coeff_in = 123, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "12300E+6111" },
    .{ .tag = "clamp_1digit", .sign = false, .q_exp_in = 6112, .coeff_in = 1, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "10E+6111" },
    .{ .tag = "clamp_33digit", .sign = false, .q_exp_in = 6112, .coeff_in = 999999999999999999999999999999999, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "9999999999999999999999999999999990E+6111" },
    .{ .tag = "at_max_34digit", .sign = false, .q_exp_in = 6111, .coeff_in = 1000000000000000000000000000000000, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000000E+6111" },
    .{ .tag = "overflow_tte", .sign = false, .q_exp_in = 6112, .coeff_in = 1000000000000000000000000000000000, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "Infinity" },
    .{ .tag = "overflow_neg_tte", .sign = true, .q_exp_in = 6112, .coeff_in = 1000000000000000000000000000000000, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "-Infinity" },
    .{ .tag = "overflow_tz", .sign = false, .q_exp_in = 6112, .coeff_in = 1000000000000000000000000000000000, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_ZERO, .expected = "9999999999999999999999999999999999E+6111" },
    .{ .tag = "overflow_tp_pos", .sign = false, .q_exp_in = 6112, .coeff_in = 1000000000000000000000000000000000, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "Infinity" },
    .{ .tag = "overflow_tp_neg", .sign = true, .q_exp_in = 6112, .coeff_in = 1000000000000000000000000000000000, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "-9999999999999999999999999999999999E+6111" },
    .{ .tag = "overflow_tn_pos", .sign = false, .q_exp_in = 6112, .coeff_in = 1000000000000000000000000000000000, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_NEGATIVE, .expected = "9999999999999999999999999999999999E+6111" },
    .{ .tag = "overflow_tn_neg", .sign = true, .q_exp_in = 6112, .coeff_in = 1000000000000000000000000000000000, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_NEGATIVE, .expected = "-Infinity" },
    .{ .tag = "overflow_via_rollover", .sign = false, .q_exp_in = 6111, .coeff_in = 9999999999999999999999999999999999, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "Infinity" },
    .{ .tag = "ub_lthalf_tte", .sign = false, .q_exp_in = -6177, .coeff_in = 1, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "0E-6176" },
    .{ .tag = "ub_half_tte", .sign = false, .q_exp_in = -6177, .coeff_in = 5, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "0E-6176" },
    .{ .tag = "ub_half_tta", .sign = false, .q_exp_in = -6177, .coeff_in = 5, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_AWAY, .expected = "1E-6176" },
    .{ .tag = "ub_gthalf_tte", .sign = false, .q_exp_in = -6177, .coeff_in = 6, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1E-6176" },
    .{ .tag = "ub_lthalf_tp_pos", .sign = false, .q_exp_in = -6177, .coeff_in = 1, .residue_in = r.RESIDUE_LT_HALF, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "1E-6176" },
    .{ .tag = "ub_lthalf_tn_pos", .sign = false, .q_exp_in = -6177, .coeff_in = 1, .residue_in = r.RESIDUE_LT_HALF, .rounding = Round.ROUND_TOWARD_NEGATIVE, .expected = "0E-6176" },
    .{ .tag = "sub_exact", .sign = false, .q_exp_in = -6177, .coeff_in = 10, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1E-6176" },
    .{ .tag = "sub_half_odd", .sign = false, .q_exp_in = -6177, .coeff_in = 15, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "2E-6176" },
    .{ .tag = "sub_half_even", .sign = false, .q_exp_in = -6177, .coeff_in = 25, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "2E-6176" },
    .{ .tag = "sub_lthalf", .sign = false, .q_exp_in = -6177, .coeff_in = 11, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1E-6176" },
    .{ .tag = "sub_gthalf", .sign = false, .q_exp_in = -6177, .coeff_in = 19, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "2E-6176" },
    .{ .tag = "sub_merge_residue", .sign = false, .q_exp_in = -6177, .coeff_in = 10, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1E-6176" },
    .{ .tag = "sub_rollover", .sign = false, .q_exp_in = -6177, .coeff_in = 99, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "10E-6176" },
    .{ .tag = "swamp_tte", .sign = false, .q_exp_in = -6200, .coeff_in = 1, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "0E-6176" },
    .{ .tag = "swamp_lthalf_tte", .sign = false, .q_exp_in = -6200, .coeff_in = 1, .residue_in = r.RESIDUE_LT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "0E-6176" },
    .{ .tag = "swamp_gthalf_tte", .sign = false, .q_exp_in = -6200, .coeff_in = 1, .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "0E-6176" },
    .{ .tag = "swamp_tp_pos", .sign = false, .q_exp_in = -6200, .coeff_in = 1, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "1E-6176" },
    .{ .tag = "swamp_tn_pos", .sign = false, .q_exp_in = -6200, .coeff_in = 1, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_NEGATIVE, .expected = "0E-6176" },
    .{ .tag = "swamp_tp_neg", .sign = true, .q_exp_in = -6200, .coeff_in = 1, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "-0E-6176" },
    .{ .tag = "swamp_tn_neg", .sign = true, .q_exp_in = -6200, .coeff_in = 1, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_NEGATIVE, .expected = "-1E-6176" },
    .{ .tag = "swamp_tz", .sign = false, .q_exp_in = -6200, .coeff_in = 1, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_ZERO, .expected = "0E-6176" },
    .{ .tag = "swamp_tta", .sign = false, .q_exp_in = -6200, .coeff_in = 1, .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_AWAY, .expected = "0E-6176" },
};

test "testRoundAndFinalize128" {
    var buf: [64]u8 = undefined;
    for (tcs) |tc| {
        const result = fin.finalize_128_ctxnull(tc.sign, tc.q_exp_in, U128{ .v = tc.coeff_in }, tc.residue_in, tc.rounding, null);
        t.expectEqualStrings(tc.expected, raw(result, &buf)) catch |e| {
            std.debug.print("case {s}\n", .{tc.tag});
            return e;
        };
        if (tc.rounding.code != Round.ROUND_TIES_TO_EVEN.code) continue;
        const quiet = fin.finalize_128_quiet(tc.sign, tc.q_exp_in, U128{ .v = tc.coeff_in }, tc.residue_in);
        try t.expectEqualStrings(tc.expected, raw(quiet, &buf));
    }
}
