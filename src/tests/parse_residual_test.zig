// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// d128_parse — IEEE 754-2019 §5.4.2 convertFromDecimalCharacter, strict form.
//
// The (input, result) coverage lives as native Rosetta cases (parse.txt), run
// through both the core and the public-API harness. What remains here is the
// handful of reject cases the space-delimited native grammar cannot carry: an
// operand that IS empty or contains whitespace can't be written as a single
// native token. These pin that the strict parser rejects them (returns false,
// never a NaN-on-error).

const std = @import("std");
const t = std.testing;
const D128 = @import("../core/d128.zig").D128;
const d128_parse = @import("../core/d128_parse.zig").d128_parse;

const whitespace_rejects = [_][]const u8{
    "", // empty string
    "1 ", // trailing space after a valid number
    "nan 1", // space between the NaN word and its payload
};

test "rejectsWhitespaceOrEmpty" {
    for (whitespace_rejects) |input| {
        var x: D128 = undefined;
        try t.expect(!d128_parse(input, &x));
    }
}
