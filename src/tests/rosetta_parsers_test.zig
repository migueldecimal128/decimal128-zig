// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Rosetta — parser smoke tests: each source parses its real corpus into
// canonical cases, every included operator is actually reached, every produced
// op is an included one (no stray keys), and operands/result survive.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const shared = @import("../core/rosetta/shared.zig");
const parsers = @import("../core/rosetta/parsers.zig");
const cse = @import("../core/rosetta/case.zig");
const Case = cse.Case;

const ParseFn = *const fn (std.mem.Allocator, []const u8, *std.ArrayList(Case)) void;

fn parseFiles(a: std.mem.Allocator, source: []const u8, files: []const []const u8, parse: ParseFn) !std.ArrayList(Case) {
    var list = std.ArrayList(Case).empty;
    for (files) |f| {
        const path = try std.fmt.allocPrint(a, "{s}/{s}/{s}", .{ shared.CORPUS_DIR, source, f });
        parse(a, try s.readResource(a, path), &list);
    }
    return list;
}

/// Shared assertions for a source's emitted cases against its include map.
fn check(a: std.mem.Allocator, cases: []const Case, source: []const u8, tag: cse.Source) !void {
    try t.expect(cases.len > 0);
    var produced = std.StringHashMap(void).init(a);
    for (cases) |c| {
        try t.expect(c.source == tag);
        try t.expect(c.operands.len > 0);
        try t.expect(c.result.len > 0);
        try produced.put(c.operation, {});
    }
    var expected = std.StringHashMap(void).init(a);
    var it = shared.map(source).?.include.iterator();
    while (it.next()) |e| {
        if (shared.tokenForCanonical(e.value_ptr.*)) |tok| try expected.put(tok, {});
    }
    // No stray ops, and every included operator is reached by the corpus.
    var stray: usize = 0;
    var pi = produced.keyIterator();
    while (pi.next()) |k| if (!expected.contains(k.*)) {
        std.debug.print("op not in include map: {s}\n", .{k.*});
        stray += 1;
    };
    var unreached: usize = 0;
    var ei = expected.keyIterator();
    while (ei.next()) |k| if (!produced.contains(k.*)) {
        std.debug.print("included operator produced no cases: {s}\n", .{k.*});
        unreached += 1;
    };
    try t.expectEqual(@as(usize, 0), stray);
    try t.expectEqual(@as(usize, 0), unreached);
}

test "fptestParserEmitsCanonicalCases" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const list = try parseFiles(a, "fptest", shared.files("fptest"), parsers.parseFptest);
    try check(a, list.items, "fptest", .Fptest);
}

test "intelParserEmitsCanonicalCases" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const list = try parseFiles(a, "intel", &.{"readtest.in"}, parsers.parseIntel);
    try check(a, list.items, "intel", .Intel);
}

test "dectestParserEmitsCanonicalCases" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const list = try parseFiles(a, "dectest", shared.files("dectest"), parsers.parseDectest);
    try check(a, list.items, "dectest", .Dectest);
}
