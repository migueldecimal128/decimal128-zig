// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Bit-for-bit regression against the Kotlin-legacy implementation. The golden
// file (resources/rosetta/golden/kotlin_logexp.txt) is in Intel readtest.in
// format, but RESULT and FLAGS are Kotlin's own output. Each case is run
// through the op with the line's rounding mode; value (bitwiseEQ) and flags
// must match exactly.
//
// Faithful-port oracle: where this port is more accurate than Kotlin, a
// last-digit divergence is reported here rather than hidden. Lines where the
// Kotlin result is known to be wrong are listed in kotlin_errors with the
// correctly rounded result, which this port must give instead.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const d = @import("../core/d128.zig");
const D128 = d.D128;
const Round = @import("../core/round.zig").Round;
const Context = @import("../core/context.zig").Context;
const Flags = @import("../core/flags.zig").Flags;
const Exception754 = @import("../core/exception754.zig").Exception754;
const bid = @import("../core/d128_codec_bid.zig");
const bid128ParseIntelHex = @import("../core/rosetta/case.zig").bid128ParseIntelHex;
const lg = @import("../core/d128_log.zig");
const ex = @import("../core/d128_exp.zig");

/// Golden lines whose Kotlin result is wrong, with the correct BID result.
/// exp of a tiny positive x under round-toward-positive: e^x > 1, so the result
/// is the next decimal128 above 1 (1.000…001, coefficient 10^33 + 1), not 1.
/// Kotlin's 38-digit exp rounded 1 + x to exactly 1; Zig's multiple-precision exp
/// rounds it correctly.
const kotlin_errors = [_][2][]const u8{
    .{ "bid128_exp 2 [00000000000000000000000000000001] [2ffe314dc6448d9338c15b0a00000000] 20", "[2ffe314dc6448d9338c15b0a00000001]" },
    .{ "bid128_exp 2 [00000000000000000000000000000003] [2ffe314dc6448d9338c15b0a00000000] 20", "[2ffe314dc6448d9338c15b0a00000001]" },
    .{ "bid128_exp 2 [0000106f4216d9dbbd95c90355555555] [2ffe314dc6448d9338c15b0a00000000] 20", "[2ffe314dc6448d9338c15b0a00000001]" },
    .{ "bid128_exp 2 [00420000000000000000000000000001] [2ffe314dc6448d9338c15b0a00000000] 20", "[2ffe314dc6448d9338c15b0a00000001]" },
    .{ "bid128_exp 2 [00420000000000000000000000000003] [2ffe314dc6448d9338c15b0a00000000] 20", "[2ffe314dc6448d9338c15b0a00000001]" },
};

// Intel rounding codes: 0 nearest-even, 1 down, 2 up, 3 toward zero, 4 nearest-away.
const rounding_map = [_]Round{ Round.ROUND_TIES_TO_EVEN, Round.ROUND_TOWARD_NEGATIVE, Round.ROUND_TOWARD_POSITIVE, Round.ROUND_TOWARD_ZERO, Round.ROUND_TIES_TO_AWAY };

// Intel readtest flag bits -> exceptions.
const flag_bits = [_]struct { bit: u8, e: Exception754 }{
    .{ .bit = 0x01, .e = Exception754.INVALID_OPERATION },
    .{ .bit = 0x04, .e = Exception754.DIVISION_BY_ZERO },
    .{ .bit = 0x08, .e = Exception754.OVERFLOW },
    .{ .bit = 0x10, .e = Exception754.UNDERFLOW },
    .{ .bit = 0x20, .e = Exception754.INEXACT },
};

fn parseBid(hex: []const u8) !D128 {
    const bits = bid128ParseIntelHex(hex) orelse return error.BadGoldenHex;
    return bid.d128_from_bid128(bits);
}

fn run(op: []const u8, f: *const fn (D128, *Context) D128) !void {
    const a = t.allocator;
    const text = try s.readResource(a, "resources/rosetta/golden/kotlin_logexp.txt");
    defer a.free(text);
    var cases: usize = 0;
    var fails: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "--")) continue;
        // <op> <rounding> [<op1>] [<res>] <flags>
        var tok: [8][]const u8 = undefined;
        var n: usize = 0;
        var it = std.mem.tokenizeAny(u8, line, " \t");
        while (it.next()) |w| : (n += 1) {
            if (n == tok.len) break;
            tok[n] = w;
        }
        if (n < 5 or !std.mem.eql(u8, tok[0], op)) continue;
        cases += 1;
        var flags = Flags.new();
        var ctx = Context.make(rounding_map[try std.fmt.parseInt(usize, tok[1], 10)], &flags);
        const actual = f(try parseBid(tok[2]), &ctx);
        var expected = try parseBid(tok[3]);
        for (kotlin_errors) |ke| {
            if (std.mem.eql(u8, ke[0], line)) expected = try parseBid(ke[1]);
        }
        const fl = try std.fmt.parseInt(u8, tok[4], 16);
        var flags_match = true;
        for (flag_bits) |fb| {
            if (ctx.isSet(fb.e) != ((fl & fb.bit) != 0)) flags_match = false;
        }
        if (!d.d128_bitwiseEQ(actual, expected) or !flags_match) {
            fails += 1;
            std.debug.print("Golden {s} mismatch: {s}\n", .{ op, line });
        }
    }
    try t.expect(cases > 0);
    try t.expectEqual(@as(usize, 0), fails);
}

test "testLn" {
    try run("bid128_log", lg.d128_log_ctx);
}

test "testLog10" {
    try run("bid128_log10", lg.d128_log10_ctx);
}

test "testExp" {
    try run("bid128_exp", ex.d128_exp_ctx);
}

test "testExp10" {
    try run("bid128_exp10", ex.d128_exp10_ctx);
}
