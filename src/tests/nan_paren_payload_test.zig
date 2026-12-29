// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// The parenthesised NaN payload — NanParenPayloadWorkOrder.md §5.
//
// `NaN(123)` is an alternative spelling of `NaN123`, positional and balanced:
// the `(` must follow the word immediately, at least one digit must appear,
// and the `)` must be the last character of the input. The two spellings are
// required to produce bit-identical values, so every acceptance case here
// asserts against its bare twin rather than against a second table of expected
// encodings — the forms cannot drift apart.

const std = @import("std");
const t = std.testing;
const d = @import("../core/d128.zig");
const D128 = d.D128;
const pm = @import("../core/d128_parse.zig");
const pr = @import("../core/d128_print.zig");

fn parse(text: []const u8) ?D128 {
    var x: D128 = undefined;
    return if (pm.d128_parse(&x, text)) x else null;
}

// Parenthesised spelling paired with the bare spelling it must equal.
const equivalent_pairs = [_][2][]const u8{
    .{ "NaN(123)", "NaN123" },
    .{ "sNaN(5)", "sNaN5" },
    .{ "-qNaN(7)", "-qNaN7" },
    .{ "nan(0)", "nan0" },
    .{ "NaN(0001)", "NaN0001" },
    .{ "-sNaN(45)", "-sNaN45" },
};

const rejects = [_][]const u8{
    "NaN()", // no digit inside the parentheses
    "NaN(", // unbalanced, no digit
    "NaN(1", // unbalanced
    "NaN(1]", // mismatched closer
    "NaN(1)2(3)", // the legacy base read this as payload 123; not this form
    "NaN(1)x", // ')' is not the last character
    "NaN)1(", // reversed
    "NaN (1)", // '(' does not follow the word immediately
    "NaN[1]", // square brackets are not this form
    "NaN{1}", // curly braces are not this form
    "NaN(abc)", // the payload alphabet is decimal digits, not strtod's
    "NaN(0x1c8)", // likewise
    "NaN(1_2)", // the underscore separator does not reach NaN payloads
};

// The spellings the restructured digit loop must not regress.
const bare_still_accepted = [_][]const u8{ "NaN", "nan", "-NaN", "qNaN", "sNaN", "-sNaN", "NaN123", "qNaN7", "sNaN5", "-sNaN45", "NaN0" };

test "parenFormEqualsBareForm" {
    for (equivalent_pairs) |pair| {
        const paren = parse(pair[0]) orelse return error.ParenRejected;
        const bare = parse(pair[1]) orelse return error.BareRejected;
        try t.expect(d.d128_bitwiseEQ(paren, bare));
    }
}

test "rejectsMalformedParenPayload" {
    for (rejects) |input| {
        t.expect(parse(input) == null) catch |e| {
            std.debug.print("d128_parse(\"{s}\") expected to fail, but succeeded\n", .{input});
            return e;
        };
    }
}

test "bareSpellingsStillParse" {
    for (bare_still_accepted) |input| try t.expect(parse(input) != null);
}

fn render(text: []const u8, buf: []u8) []const u8 {
    const n = pr.d128_format(buf, pm.d128_parseOrNaN(text), pr.FORMAT_AUTO);
    return buf[0..@intCast(n)];
}

// Rendering never emits parentheses — a value parsed from the parenthesised
// form prints back in the bare form.
test "rendersBare" {
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("NaN123", render("NaN(123)", &buf));
    try t.expectEqualStrings("-sNaN45", render("-sNaN(45)", &buf));
    try t.expectEqualStrings("NaN1", render("NaN(0001)", &buf));
    try t.expectEqualStrings("NaN", render("NaN(0)", &buf));
}

// The 33-digit limit counts digits AS WRITTEN, inside the parentheses exactly as
// it counts bare ones: 34 digits is non-canonical and reads as payload zero
// (IEEE 754-2019 §3.5.2).
test "digitLimitCountsAsWritten" {
    const paren33 = parse("NaN(" ++ "9" ** 33 ++ ")") orelse return error.Rejected;
    const bare33 = parse("NaN" ++ "9" ** 33) orelse return error.Rejected;
    try t.expect(d.d128_bitwiseEQ(paren33, bare33));
    try t.expect(d.d128_nanPayload(paren33).v != 0);
    const paren34 = parse("NaN(" ++ "9" ** 34 ++ ")") orelse return error.Rejected;
    try t.expectEqual(@as(u128, 0), d.d128_nanPayload(paren34).v);
}
