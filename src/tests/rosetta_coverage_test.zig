// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Rosetta — what this port checks about the shared run set
//! (RosettaHarnessAlignmentWorkOrder.md R-2).
//!
//! The partition itself (every corpus token in exactly one of include / exclude,
//! no stale keys, every skip matching a case, file lists matching the corpus
//! directories) is checked once, in resources/rosetta/check_rosetta.py, run by
//! the resources CI. This port checks the part only it can:
//!
//!   - the shared data loads, every include value has a CANONICAL entry, and
//!     every dispatch token CANONICAL names has an arm (an arity), standing in
//!     for Swift's compiler check, since Zig dispatches on strings;
//!   - the scope rules this port's dectest parser applies itself agree with the
//!     data.

const std = @import("std");
const shared = @import("../core/rosetta/shared.zig");
const parsers = @import("../core/rosetta/parsers.zig");
const dispatch = @import("../core/rosetta/dispatch.zig");
const Case = @import("../core/rosetta/case.zig").Case;

test "sharedDataLoads" {
    for (shared.errors()) |e| std.debug.print("shared Rosetta data: {s}\n", .{e});
    try std.testing.expect(shared.errors().len == 0);
    for (shared.MAPPED_SOURCES) |src| {
        try std.testing.expect(shared.files(src).len > 0);
        try std.testing.expect(shared.map(src).?.include.count() > 0);
    }
    // Every include target has a dispatch arm with an arity, so an included
    // operator can't reach the runner unrunnable.
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const tokens = shared.includedTokens(arena.allocator());
    try std.testing.expect(tokens.len > 0);
    var missing: usize = 0;
    for (tokens) |t| {
        if (dispatch.arity(t) == null) {
            std.debug.print("include target with no arity: {s}\n", .{t});
            missing += 1;
        }
    }
    try std.testing.expect(missing == 0);
}

test "dectestScopeMatchesParser" {
    // The parser runs exactly the GDAS rounding modes dectest.map lists.
    const gdas = [_][]const u8{ "ceiling", "down", "floor", "half_down", "half_even", "half_up", "up", "05up" };
    const listed = shared.scope("dectest", "rounding") orelse return error.NoRoundingScope;
    for (gdas) |mode| {
        var in_list = false;
        var it = std.mem.splitScalar(u8, listed, ',');
        while (it.next()) |x| {
            if (std.mem.eql(u8, x, mode)) in_list = true;
        }
        const runs = parsers.roundingFromName(mode) != null;
        if (in_list != runs) std.debug.print("dectest rounding '{s}': dectest.map and the parser disagree\n", .{mode});
        try std.testing.expect(in_list == runs);
    }

    // The parser drops a case with a bare `#` operand.
    try std.testing.expectEqualStrings("#", shared.scope("dectest", "null-operand") orelse "");
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var list = std.ArrayList(Case).empty;
    parsers.parseDectest(arena.allocator(), "rounding: half_even\nt1 add # 1 -> NaN\n", &list);
    try std.testing.expect(list.items.len == 0);

    try std.testing.expectEqualStrings("34", shared.scope("dectest", "precision") orelse "");
}
