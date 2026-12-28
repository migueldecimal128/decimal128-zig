// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// d128_sqrt — IEEE 754-2019 §5.4.1 squareRoot.
//
// The value/flags coverage — exact perfect squares, the special non-finite /
// negative dispatch, and the correctly-rounded reference table — lives as
// native Rosetta cases (sqrt.txt). What remains here is structural, not an
// (op, operands, result) tuple: the directed-rounding bracket property over a
// large pseudo-random sweep. (root−1ulp)² rounded toward zero and (root+1ulp)²
// rounded toward +∞ must straddle the radicand. Directed rounding only widens
// the bracket, so a correctly-rounded root never false-fails; a root off by
// >1 ulp is still caught.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const Round = @import("../core/round.zig").Round;
const d128_sqrt_tte = @import("../core/d128_sqrt.zig").d128_sqrt_tte;
const nud = @import("../core/d128_next_up_down.zig");
const d128_multiply_rnd = @import("../core/d128_arith_mul.zig").d128_multiply_rnd;
const d128_cmp754Quiet = @import("../core/d128_arith_compare.zig").d128_cmp754Quiet;
const CMP754_EQ = @import("../core/comparison754.zig").CMP754_EQ;

const bracket_cases = [_][]const u8{
    "1",       "2",      "3",       "4",       "5",       "7",       "11",                                 "1.5",                                "0.5",                                "0.25",
    "1E-100",  "1E+100", "1E-6000", "1E+6000", "7E-5000", "3E+5000", "1234567890123456789012345678901234", "9999999999999999999999999999999999", "1000000000000000000000000000000000", "9.999999999999999999999999999999999E+6144",
    "1E-6143",
};

test "testBracketFixed" {
    for (bracket_cases) |c| try bracket(c);
}

test "testBracketPseudoRandom" {
    // Deterministic LCG — reproducible, no clock/random dependency.
    var state: u64 = 0x2545F4914F6CDD1D;
    var i: usize = 0;
    while (i < 20000) : (i += 1) {
        var buf: [64]u8 = undefined;
        var n: usize = 0;
        state = state *% 6364136223846793005 +% 1442695040888963407;
        const digit_len = state % 34 + 1;
        state = state *% 6364136223846793005 +% 1442695040888963407;
        buf[n] = @intCast('1' + state % 9); // 1-9
        n += 1;
        var j: u64 = 1;
        while (j < digit_len) : (j += 1) {
            state = state *% 6364136223846793005 +% 1442695040888963407;
            buf[n] = @intCast('0' + state % 10); // 0-9
            n += 1;
        }
        state = state *% 6364136223846793005 +% 1442695040888963407;
        const exp = @as(i64, @intCast(state % (6111 + 6176))) - 6176;
        const tail = try std.fmt.bufPrint(buf[n..], "E{d}", .{exp});
        try bracket(buf[0 .. n + tail.len]);
    }
}

/// A correctly-rounded sqrt s of r satisfies (s−1ulp)² ≤ r ≤ (s+1ulp)².
/// The squares are rounded *outward* (minus toward zero, plus toward +∞)
/// so the bracket only ever widens — no false failures, while a root off
/// by more than 1 ulp still escapes the bracket.
fn bracket(text: []const u8) !void {
    const radicand = s.dec(text);
    const root = d128_sqrt_tte(radicand);
    const minus = nud.d128_nextDown_ctxnull(root, null);
    const minus_squared = d128_multiply_rnd(minus, minus, Round.ROUND_TOWARD_ZERO);
    const plus = nud.d128_nextUp_ctxnull(root, null);
    const plus_squared = d128_multiply_rnd(plus, plus, Round.ROUND_TOWARD_POSITIVE);
    // "≤" is LT or EQ, i.e. compare code ≤ CMP754_EQ (excludes GT, UNORDERED).
    t.expect(d128_cmp754Quiet(minus_squared, radicand) <= CMP754_EQ) catch |e| {
        std.debug.print("sqrt too high for {s}\n", .{text});
        return e;
    };
    t.expect(d128_cmp754Quiet(radicand, plus_squared) <= CMP754_EQ) catch |e| {
        std.debug.print("sqrt too low for {s}\n", .{text});
        return e;
    };
}
