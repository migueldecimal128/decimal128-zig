// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
// Round-trip tests for d128_to_bid128 / d128_from_bid128, bit-exact known
// vectors in the Intel BID hex format, and the hex parser itself.

const d = @import("../core/d128.zig");
const D128 = d.D128;
const c = @import("../core/d128_codec_bid.zig");
const d128_parse = @import("../core/d128_parse.zig").d128_parse;
const bid128ParseIntelHex = @import("../core/rosetta/case.zig").bid128ParseIntelHex;

fn parse(s: []const u8) !D128 {
    var x: D128 = undefined;
    if (!d128_parse(s, &x)) {
        std.debug.print("failed to parse {s}\n", .{s});
        return error.Parse;
    }
    return x;
}

// (name, input parsed into a D128)
const round_trip_cases = [_][2][]const u8{
    .{ "posZero_q0", "0" },
    .{ "negZero_q0", "-0" },
    .{ "posZero_q_neg1", "0.0" },
    .{ "posZero_q_neg2", "0.00" },
    .{ "posZero_q_min", "0E-6176" },
    .{ "posZero_q_max", "0E+6111" },
    .{ "negZero_q_min", "-0E-6176" },
    .{ "negZero_q_max", "-0E+6111" },
    .{ "one", "1" },
    .{ "negOne", "-1" },
    .{ "two", "2" },
    .{ "seven", "7" },
    .{ "oneDotZero", "1.0" },
    .{ "oneDotZeroZero", "1.00" },
    .{ "tenE5", "1E+5" },
    .{ "negTenE5", "-1E+5" },
    .{ "coeff_bit113_set", "10384593717069655257060992658440192" },
    .{ "eighteen_nines", "999999999999999999" },
    .{ "nineteen_ones", "1111111111111111111" },
    .{ "thirtyThree_nines", "999999999999999999999999999999999" },
    .{ "max34_nines", "9999999999999999999999999999999999" },
    .{ "neg_max34_nines", "-9999999999999999999999999999999999" },
    .{ "max34_q_max", "9999999999999999999999999999999999E+6111" },
    .{ "neg_max34_q_max", "-9999999999999999999999999999999999E+6111" },
    .{ "pi_34digits", "3.141592653589793238462643383279503" },
    .{ "e_34digits", "2.718281828459045235360287471352662" },
    .{ "varied_digits_34", "1234567890123456789012345678901234" },
    .{ "one_q_max", "1E+6111" },
    .{ "one_q_min", "1E-6176" },
    .{ "posInfinity", "Infinity" },
    .{ "negInfinity", "-Infinity" },
    .{ "posQNaN", "NaN" },
    .{ "negQNaN", "-NaN" },
    .{ "posSNaN", "sNaN" },
    .{ "negSNaN", "-sNaN" },
    .{ "qnan_payload_1", "NaN1" },
    .{ "qnan_payload_12345", "NaN12345" },
    .{ "snan_payload_12345", "sNaN12345" },
    .{ "negQnan_payload_12345", "-NaN12345" },
    .{ "negSnan_payload_12345", "-sNaN12345" },
    .{ "qnan_payload_18digit", "NaN123456789012345678" },
    .{ "qnan_payload_19digit", "NaN1234567890123456789" },
    .{ "qnan_payload_max33digit", "NaN999999999999999999999999999999999" },
    .{ "snan_payload_max33digit", "sNaN999999999999999999999999999999999" },
    .{ "qnan_payload_leading_eight", "NaN800000000000000000000000000000000" },
    .{ "qnan_payload_leading_nine", "NaN900000000000000000000000000000000" },
};

test "roundTrip_allCases" {
    for (round_trip_cases) |tc| {
        const original = try parse(tc[1]);
        const decoded = c.d128_from_bid128(c.d128_to_bid128(original));
        t.expect(d.d128_bitwiseEQ(decoded, original)) catch |e| {
            std.debug.print("Round-trip mismatch for {s}\n", .{tc[0]});
            return e;
        };
        // Cross-check classification flags survived (paranoia).
        try t.expectEqual(d.d128_isNaN(original), d.d128_isNaN(decoded));
        try t.expectEqual(d.d128_isSignaling(original), d.d128_isSignaling(decoded));
        try t.expectEqual(d.d128_isInfinite(original), d.d128_isInfinite(decoded));
        try t.expectEqual(d.d128_isZero(original), d.d128_isZero(decoded));
        try t.expectEqual(d.d128_signFlag(original), d.d128_signFlag(decoded));
        if (d.d128_isFiniteNonzero(original)) try t.expectEqual(d.d128_qExp(original), d.d128_qExp(decoded));
        if (d.d128_isNaN(original)) try t.expectEqual(d.d128_nanPayload(original).v, d.d128_nanPayload(decoded).v);
    }
}

// (name, hex wire form, canonical string spelling of the same value)
const known_vectors = [_][3][]const u8{
    .{ "posZero_q0", "[30400000000000000000000000000000]", "0" },
    .{ "negZero_q0", "[B0400000000000000000000000000000]", "-0" },
    .{ "posOne_q0", "[30400000000000000000000000000001]", "1" },
    .{ "negOne_q0", "[B0400000000000000000000000000001]", "-1" },
    .{ "posInfinity", "[78000000000000000000000000000000]", "Infinity" },
    .{ "negInfinity", "[F8000000000000000000000000000000]", "-Infinity" },
    .{ "posQNaN", "[7C000000000000000000000000000000]", "NaN" },
    .{ "negQNaN", "[FC000000000000000000000000000000]", "-NaN" },
    .{ "posSNaN", "[7E000000000000000000000000000000]", "sNaN" },
    .{ "negSNaN", "[FE000000000000000000000000000000]", "-sNaN" },
    .{ "posOne_q0_commaForm", "[3040000000000000,0000000000000001]", "1" },
    .{ "qnan_payload_1", "[7C000000000000000000000000000001]", "NaN1" },
    .{ "snan_payload_12345", "[7E000000000000000000000000003039]", "sNaN12345" },
};

test "knownVectors" {
    for (known_vectors) |tc| {
        const expected = bid128ParseIntelHex(tc[1]) orelse return error.BadHex;
        // Decode the wire form, then parse the string spelling, and check they match.
        const parsed = try parse(tc[2]);
        t.expect(d.d128_bitwiseEQ(c.d128_from_bid128(expected), parsed)) catch |e| {
            std.debug.print("decode vs. string-parse mismatch for {s}\n", .{tc[0]});
            return e;
        };
        // Re-encode and check that we recover the same bits.
        try t.expectEqual(expected.v, c.d128_to_bid128(parsed).v);
    }
}

// (name, input, expected; null means the parser should reject the input)
const HexCase = struct { name: []const u8, input: []const u8, expected: ?u128 };
const hex_parser_cases = [_]HexCase{
    .{ .name = "zero_single", .input = "[00000000000000000000000000000000]", .expected = @as(u128, 0x0) },
    .{ .name = "zero_comma", .input = "[0000000000000000,0000000000000000]", .expected = @as(u128, 0x0) },
    .{ .name = "one_single", .input = "[00000000000000000000000000000001]", .expected = @as(u128, 0x1) },
    .{ .name = "one_comma", .input = "[0000000000000000,0000000000000001]", .expected = @as(u128, 0x1) },
    .{ .name = "lowercase_hex", .input = "[bc92000000000000,0000000000000000]", .expected = @as(u128, 0xBC920000000000000000000000000000) },
    .{ .name = "uppercase_hex", .input = "[BC92000000000000,0000000000000000]", .expected = @as(u128, 0xBC920000000000000000000000000000) },
    .{ .name = "mixed_case_hex", .input = "[291a7e63609Fe325,01E21199F946252B]", .expected = @as(u128, 0x291A7E63609FE32501E21199F946252B) },
    .{ .name = "all_ones", .input = "[FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF]", .expected = @as(u128, 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF) },
    .{ .name = "rejected_empty", .input = "", .expected = null },
    .{ .name = "rejected_missing_open", .input = "30400000000000000000000000000000]", .expected = null },
    .{ .name = "rejected_missing_close", .input = "[30400000000000000000000000000000", .expected = null },
    .{ .name = "rejected_no_brackets", .input = "30400000000000000000000000000000", .expected = null },
    .{ .name = "rejected_too_short", .input = "[3040000000000000000000000000000]", .expected = null },
    .{ .name = "rejected_too_long", .input = "[304000000000000000000000000000000]", .expected = null },
    .{ .name = "rejected_comma_wrong_pos", .input = "[304000000000000,00000000000000000]", .expected = null },
    .{ .name = "rejected_non_hex_char", .input = "[30400000000000G00000000000000000]", .expected = null },
    .{ .name = "rejected_non_hex_comma_form", .input = "[3040000000000000,000000000000000G]", .expected = null },
};

test "parseIntelHex_allCases" {
    for (hex_parser_cases) |tc| {
        const got: ?u128 = if (bid128ParseIntelHex(tc.input)) |u| u.v else null;
        t.expectEqual(tc.expected, got) catch |e| {
            std.debug.print("parse result mismatch for {s}\n", .{tc.name});
            return e;
        };
    }
}
