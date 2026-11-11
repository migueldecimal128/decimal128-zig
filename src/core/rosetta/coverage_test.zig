//! Rosetta operator-coverage meta-tests (Rosetta.md §9). For each corpus source,
//! every distinct operator token the corpus contains must be in exactly one of
//! that source's INCLUDE / EXCLUDE tables (maps.zig):
//!
//!   - in NEITHER -> "undecided operator(s)" (corpus drift, e.g. a refreshed
//!                   readtest.in adds a new bid128_ op)
//!   - in BOTH    -> "contradictory decision"
//!   - a table key the corpus no longer contains -> "stale", prune it
//!
//! INCLUDE = what runs; EXCLUDE = what doesn't, with a reason. Mirrors the Swift
//! TestRosettaCoverage and the Rust coverage.rs. `native` is exempt: its tokens
//! are canonical names, and an unknown one already panics in the parser.

const std = @import("std");
const maps = @import("maps.zig");
const Pair = maps.Pair;
const TokenSet = maps.TokenSet;
const parsers = @import("parsers.zig");
const dispatch = @import("dispatch.zig");

const CORPUS_DIR = "resources/rosetta";
const MAX_FILE: usize = 32 * 1024 * 1024;

fn readFile(a: std.mem.Allocator, io: std.Io, path: []const u8) []const u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(MAX_FILE)) catch |e| std.debug.panic("cannot read corpus file {s}: {s}", .{ path, @errorName(e) });
}

fn inTable(table: []const Pair, key: []const u8) bool {
    return maps.lookup(table, key) != null;
}

/// The partition check. Returns one message per violation (empty = pass).
fn partitionErrors(a: std.mem.Allocator, source: []const u8, corpus: *const TokenSet, include: []const Pair, exclude: []const Pair) std.ArrayList([]const u8) {
    var errors = std.ArrayList([]const u8).empty;
    const add = struct {
        fn f(al: std.mem.Allocator, list: *std.ArrayList([]const u8), comptime fmt: []const u8, args: anytype) void {
            list.append(al, std.fmt.allocPrint(al, fmt, args) catch @panic("oom")) catch @panic("oom");
        }
    }.f;

    if (corpus.count() == 0) add(a, &errors, "{s}: no operators found in the corpus — path or parser broken?", .{source});

    var both = std.ArrayList(u8).empty;
    for (include) |p| {
        if (inTable(exclude, p[0])) both.print(a, " {s}", .{p[0]}) catch @panic("oom");
    }
    if (both.items.len != 0) add(a, &errors, "{s}: contradictory decision for:{s}", .{ source, both.items });

    var undecided = std.ArrayList(u8).empty;
    for (corpus.keys()) |t| {
        if (!inTable(include, t) and !inTable(exclude, t)) undecided.print(a, "\n  {s}", .{t}) catch @panic("oom");
    }
    if (undecided.items.len != 0) add(a, &errors, "{s}: undecided operator(s) — add to INCLUDE or EXCLUDE:{s}", .{ source, undecided.items });

    var stale = std.ArrayList(u8).empty;
    for ([_][]const Pair{ include, exclude }) |table| {
        for (table) |p| {
            if (!corpus.contains(p[0])) stale.print(a, "\n  {s}", .{p[0]}) catch @panic("oom");
        }
    }
    if (stale.items.len != 0) add(a, &errors, "{s}: table key(s) not in the corpus — prune from INCLUDE/EXCLUDE:{s}", .{ source, stale.items });

    var no_reason = std.ArrayList(u8).empty;
    for (exclude) |p| {
        if (std.mem.trim(u8, p[1], " \t").len == 0) no_reason.print(a, " {s}", .{p[0]}) catch @panic("oom");
    }
    if (no_reason.items.len != 0) add(a, &errors, "{s}: exclusion(s) with no reason:{s}", .{ source, no_reason.items });

    return errors;
}

fn expectNoErrors(errors: std.ArrayList([]const u8)) !void {
    if (errors.items.len == 0) return;
    for (errors.items) |e| std.debug.print("{s}\n", .{e});
    return error.RosettaCoverage;
}

test "rosetta intel operator coverage" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    const io = threaded.io();

    const path = std.fmt.allocPrint(a, "{s}/intel/{s}", .{ CORPUS_DIR, parsers.INTEL_FILE }) catch @panic("oom");
    const corpus = maps.intelCorpusTokens(a, readFile(a, io, path));
    try expectNoErrors(partitionErrors(a, "intel", &corpus, &maps.INTEL_INCLUDE, &maps.INTEL_EXCLUDE));
}

test "rosetta dectest operator coverage" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    const io = threaded.io();

    var corpus: TokenSet = .empty;
    for (dispatch.DECTEST_FILES) |file| {
        const path = std.fmt.allocPrint(a, "{s}/dectest/{s}", .{ CORPUS_DIR, file }) catch @panic("oom");
        const one = maps.dectestCorpusTokens(a, readFile(a, io, path));
        for (one.keys()) |k| corpus.put(a, k, {}) catch @panic("oom");
    }
    try expectNoErrors(partitionErrors(a, "dectest", &corpus, &maps.DECTEST_INCLUDE, &maps.DECTEST_EXCLUDE));
}

test "rosetta fptest operator coverage" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    const io = threaded.io();

    var corpus: TokenSet = .empty;
    for (parsers.FPTEST_FILES) |file| {
        const path = std.fmt.allocPrint(a, "{s}/fptest/{s}", .{ CORPUS_DIR, file }) catch @panic("oom");
        const one = maps.fptestCorpusTokens(a, readFile(a, io, path));
        for (one.keys()) |k| corpus.put(a, k, {}) catch @panic("oom");
    }
    try expectNoErrors(partitionErrors(a, "fptest", &corpus, &maps.FPTEST_INCLUDE, &maps.FPTEST_EXCLUDE));
}

// Every token an INCLUDE table maps to has a dispatch arm with an arity, so an
// included operator can't reach the runner unrunnable. Zig dispatches on
// strings, so this stands in for Swift's compile-time exhaustiveness check.
test "rosetta include targets have arity" {
    var missing: usize = 0;
    const tables = [_]struct { []const u8, []const Pair }{
        .{ "intel", &maps.INTEL_INCLUDE },
        .{ "dectest", &maps.DECTEST_INCLUDE },
        .{ "fptest", &maps.FPTEST_INCLUDE },
    };
    for (tables) |t| {
        for (t[1]) |p| {
            if (dispatch.arity(p[1]) == null) {
                std.debug.print("include target with no arity: {s}: {s} -> {s}\n", .{ t[0], p[0], p[1] });
                missing += 1;
            }
        }
    }
    try std.testing.expectEqual(@as(usize, 0), missing);
}
