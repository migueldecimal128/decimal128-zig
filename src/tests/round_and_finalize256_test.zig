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
    const n = pr.d128_format(buf, x, pr.FORMAT_COEFFICIENT_QEXP);
    return buf[0..@intCast(n)];
}
const U256 = @import("../primitive/u256.zig").U256;

const TC = struct {
    tag: []const u8,
    sign: bool,
    q_exp_in: i64,
    str256: []const u8,
    residue_in: r.Residue,
    rounding: Round,
    expected: []const u8,
};

const tcs = [_]TC{
    .{ .tag = "delegate_one_e1", .sign = false, .q_exp_in = 1, .str256 = "1", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1E+1" },
    .{ .tag = "delegate_max34", .sign = false, .q_exp_in = 0, .str256 = "1234567890123456789012345678901234", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1234567890123456789012345678901234E+0" },
    .{ .tag = "delegate_38digit_trunc", .sign = false, .q_exp_in = 0, .str256 = "12345678901234567890123456789012345678", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1234567890123456789012345678901235E+4" },
    .{ .tag = "trunc_5_exact", .sign = false, .q_exp_in = 0, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000000E+5" },
    .{ .tag = "trunc_half_even", .sign = false, .q_exp_in = 0, .str256 = "100000000000000000000000000000000050000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000000E+5" },
    .{ .tag = "trunc_half_odd", .sign = false, .q_exp_in = 0, .str256 = "100000000000000000000000000000000150000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000002E+5" },
    .{ .tag = "trunc_lthalf", .sign = false, .q_exp_in = 0, .str256 = "100000000000000000000000000000000000001", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000000E+5" },
    .{ .tag = "trunc_gthalf", .sign = false, .q_exp_in = 0, .str256 = "100000000000000000000000000000000070000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000001E+5" },
    .{ .tag = "trunc_half_tta", .sign = false, .q_exp_in = 0, .str256 = "100000000000000000000000000000000050000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_AWAY, .expected = "1000000000000000000000000000000001E+5" },
    .{ .tag = "trunc_gthalf_tz", .sign = false, .q_exp_in = 0, .str256 = "100000000000000000000000000000000070000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_ZERO, .expected = "1000000000000000000000000000000000E+5" },
    .{ .tag = "trunc_merge_inbound_gthalf", .sign = false, .q_exp_in = 0, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_GT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000000E+5" },
    .{ .tag = "trunc_merge_half_half", .sign = false, .q_exp_in = 0, .str256 = "100000000000000000000000000000000050000", .residue_in = r.RESIDUE_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000001E+5" },
    .{ .tag = "trunc_merge_half_lthalf", .sign = false, .q_exp_in = 0, .str256 = "100000000000000000000000000000000050000", .residue_in = r.RESIDUE_LT_HALF, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000001E+5" },
    .{ .tag = "trunc_50digit", .sign = false, .q_exp_in = 0, .str256 = "12345678901234567890123456789012345678901234567890", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1234567890123456789012345678901235E+16" },
    .{ .tag = "trunc_77digit_max", .sign = false, .q_exp_in = 0, .str256 = "99999999999999999999999999999999999999999999999999999999999999999999999999999", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000000E+44" },
    .{ .tag = "rollover_via_trunc_gthalf", .sign = false, .q_exp_in = 0, .str256 = "999999999999999999999999999999999999999", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000000E+6" },
    .{ .tag = "rollover_40digit", .sign = false, .q_exp_in = 0, .str256 = "9999999999999999999999999999999999999999", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000000E+7" },
    .{ .tag = "overflow_39digit_tte", .sign = false, .q_exp_in = 6111, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "Infinity" },
    .{ .tag = "overflow_39digit_neg_tte", .sign = true, .q_exp_in = 6111, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "-Infinity" },
    .{ .tag = "overflow_39digit_tz", .sign = false, .q_exp_in = 6111, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_ZERO, .expected = "9999999999999999999999999999999999E+6111" },
    .{ .tag = "overflow_39digit_tp_pos", .sign = false, .q_exp_in = 6111, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "Infinity" },
    .{ .tag = "overflow_39digit_tp_neg", .sign = true, .q_exp_in = 6111, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "-9999999999999999999999999999999999E+6111" },
    .{ .tag = "overflow_39digit_tn_pos", .sign = false, .q_exp_in = 6111, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_NEGATIVE, .expected = "9999999999999999999999999999999999E+6111" },
    .{ .tag = "overflow_39digit_tn_neg", .sign = true, .q_exp_in = 6111, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_NEGATIVE, .expected = "-Infinity" },
    .{ .tag = "overflow_via_rollover", .sign = false, .q_exp_in = 6106, .str256 = "999999999999999999999999999999999999999", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "Infinity" },
    .{ .tag = "underflow_39digit_subnormal", .sign = false, .q_exp_in = -6216, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "0E-6176" },
    .{ .tag = "underflow_at_qtiny", .sign = false, .q_exp_in = -6181, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "1000000000000000000000000000000000E-6176" },
    .{ .tag = "underflow_40digit", .sign = false, .q_exp_in = -6217, .str256 = "1000000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "0E-6176" },
    .{ .tag = "swamped_39digit", .sign = false, .q_exp_in = -7000, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_EVEN, .expected = "0E-6176" },
    .{ .tag = "swamped_39digit_tta", .sign = false, .q_exp_in = -7000, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TIES_TO_AWAY, .expected = "0E-6176" },
    .{ .tag = "swamped_39digit_tp_pos", .sign = false, .q_exp_in = -7000, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "1E-6176" },
    .{ .tag = "swamped_39digit_tn_pos", .sign = false, .q_exp_in = -7000, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_NEGATIVE, .expected = "0E-6176" },
    .{ .tag = "swamped_39digit_tp_neg", .sign = true, .q_exp_in = -7000, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_POSITIVE, .expected = "-0E-6176" },
    .{ .tag = "swamped_39digit_tn_neg", .sign = true, .q_exp_in = -7000, .str256 = "100000000000000000000000000000000000000", .residue_in = r.RESIDUE_EXACT, .rounding = Round.ROUND_TOWARD_NEGATIVE, .expected = "-1E-6176" },
};

test "testRoundAndFinalize256" {
    var buf: [64]u8 = undefined;
    for (tcs) |tc| {
        const x = U256.from(tc.str256);
        const result = fin.finalize_256_ctxnull(tc.sign, tc.q_exp_in, x, tc.residue_in, tc.rounding, null);
        t.expectEqualStrings(tc.expected, raw(result, &buf)) catch |e| {
            std.debug.print("case {s}\n", .{tc.tag});
            return e;
        };
        if (tc.rounding.code != Round.ROUND_TIES_TO_EVEN.code) continue;
        const quiet = fin.finalize_256_ctxnull(tc.sign, tc.q_exp_in, x, tc.residue_in, Round.ROUND_TIES_TO_EVEN, null);
        try t.expectEqualStrings(tc.expected, raw(quiet, &buf));
    }
}
