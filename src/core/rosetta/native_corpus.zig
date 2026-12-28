// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The native corpus files a Rosetta runner runs: every file in
//! `resources/rosetta/native.index`, minus this port's lines in
//! `resources/rosetta/native.exclude` (NativeCorpusExclusionWorkOrder.md). Ports
//! never list `native/` themselves, so excluding or re-enabling a file is a
//! change in decimal128-resources only.
//!
//! native.exclude lines: `<port>[:<runner>] <file> <reason>`, `#` comments. A
//! line without a runner applies to every runner of the port. Errors (D-4): an
//! exclusion of ours naming a file not in the index, an exclusion with no
//! reason, an index entry with no file on disk. Mirrors the Swift reference
//! (Tests/Decimal128Tests/rosetta/NativeCorpus.swift).

const std = @import("std");
const Io = std.Io;
const Dir = std.Io.Dir;

pub const PORT = "zig";
const MAX_FILE: usize = 1024 * 1024;

pub const Exclusion = struct { file: []const u8, reason: []const u8 };

pub const Selection = struct {
    run: std.ArrayList([]const u8) = .empty,
    excluded: std.ArrayList(Exclusion) = .empty,
};

pub const FailureKind = enum { missing_reason, stale_exclusion, missing_file };

/// Why `select` / `selection` failed: the kind, the native.exclude line number
/// (0 for an index problem) and the file named.
pub const Failure = struct { kind: FailureKind, line: usize, file: []const u8 = "" };

pub fn describe(f: Failure, buf: []u8) []const u8 {
    return switch (f.kind) {
        .missing_reason => std.fmt.bufPrint(buf, "native.exclude:{d}: exclusion has no reason", .{f.line}),
        .stale_exclusion => std.fmt.bufPrint(buf, "native.exclude:{d}: {s} is not in native.index (stale exclusion)", .{ f.line, f.file }),
        .missing_file => std.fmt.bufPrint(buf, "native.index lists {s}, which is not in native/", .{f.file}),
    } catch "native corpus error";
}

const Line = struct { number: usize, text: []const u8 };

/// Lines that are not blank or `#` comments, trimmed, with 1-based numbers.
fn contentLines(a: std.mem.Allocator, text: []const u8) std.ArrayList(Line) {
    var out = std.ArrayList(Line).empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (it.next()) |raw| {
        n += 1;
        const t = std.mem.trim(u8, raw, " \t\r");
        if ((t.len == 0) or (t[0] == '#')) continue;
        out.append(a, .{ .number = n, .text = t }) catch @panic("oom");
    }
    return out;
}

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| {
        if (std.mem.eql(u8, x, s)) return true;
    }
    return false;
}

/// The selection for `port`/`runner` from the two files' text. Pure: no disk
/// access. On error, `failure` says why.
pub fn select(a: std.mem.Allocator, index: []const u8, exclude: []const u8, port: []const u8, runner: []const u8, failure: *Failure) error{NativeCorpus}!Selection {
    var files = std.ArrayList([]const u8).empty;
    for (contentLines(a, index).items) |l| files.append(a, l.text) catch @panic("oom");

    var sel = Selection{};
    var excludedFiles = std.ArrayList([]const u8).empty;
    for (contentLines(a, exclude).items) |l| {
        var it = std.mem.tokenizeAny(u8, l.text, " \t");
        const scope = it.next().?;
        const colon = std.mem.indexOfScalar(u8, scope, ':');
        const linePort = if (colon) |c| scope[0..c] else scope;
        const lineRunner = if (colon) |c| scope[c + 1 ..] else "";
        if (!std.mem.eql(u8, linePort, port)) continue; // another port's line
        if ((lineRunner.len != 0) and !std.mem.eql(u8, lineRunner, runner)) continue; // another runner's
        const file = it.next() orelse "";
        const reason = std.mem.trim(u8, it.rest(), " \t");
        if ((file.len == 0) or (reason.len == 0)) {
            failure.* = .{ .kind = .missing_reason, .line = l.number };
            return error.NativeCorpus;
        }
        if (!contains(files.items, file)) {
            failure.* = .{ .kind = .stale_exclusion, .line = l.number, .file = file };
            return error.NativeCorpus;
        }
        if (!contains(excludedFiles.items, file)) {
            excludedFiles.append(a, file) catch @panic("oom");
            sel.excluded.append(a, .{ .file = file, .reason = reason }) catch @panic("oom");
        }
    }
    for (files.items) |f| {
        if (!contains(excludedFiles.items, f)) sel.run.append(a, f) catch @panic("oom");
    }
    return sel;
}

/// The selection for one of this port's runners (`core` or `wrapper`), read from
/// `<corpus_dir>/native.index` and `native.exclude`; checks that every indexed
/// file exists, and prints the run count and each exclusion with its reason
/// (D-6). Panics with the reason on any error, like the corpus readers.
pub fn selection(a: std.mem.Allocator, io: Io, corpus_dir: []const u8, runner: []const u8) Selection {
    const index = readFile(a, io, corpus_dir, "native.index");
    const exclude = readFile(a, io, corpus_dir, "native.exclude");
    var failure: Failure = .{ .kind = .missing_file, .line = 0 };
    var buf: [256]u8 = undefined;
    const sel = select(a, index, exclude, PORT, runner, &failure) catch std.debug.panic("{s}", .{describe(failure, &buf)});
    for (sel.run.items) |f| {
        const path = std.fmt.allocPrint(a, "{s}/native/{s}", .{ corpus_dir, f }) catch @panic("oom");
        Dir.cwd().access(io, path, .{}) catch std.debug.panic("{s}", .{describe(.{ .kind = .missing_file, .line = 0, .file = f }, &buf)});
    }
    if (sel.run.items.len == 0) std.debug.panic("native.index selects no files for {s}:{s}", .{ PORT, runner });
    std.debug.print("\nnative {s}: {d} files, {d} excluded\n", .{ runner, sel.run.items.len, sel.excluded.items.len });
    for (sel.excluded.items) |e| std.debug.print("    excluded {s}: {s}\n", .{ e.file, e.reason });
    return sel;
}

fn readFile(a: std.mem.Allocator, io: Io, dir: []const u8, name: []const u8) []const u8 {
    const path = std.fmt.allocPrint(a, "{s}/{s}", .{ dir, name }) catch @panic("oom");
    return Dir.cwd().readFileAlloc(io, path, a, .limited(MAX_FILE)) catch |e| std.debug.panic("cannot read {s}: {s}", .{ path, @errorName(e) });
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const INDEX = "# header comment\nadd.txt\npow.txt\n\npown.txt\n";

fn names(sel: Selection) []const []const u8 {
    return sel.run.items;
}

fn eqNames(got: []const []const u8, want: []const []const u8) bool {
    if (got.len != want.len) return false;
    for (got, want) |g, w| {
        if (!std.mem.eql(u8, g, w)) return false;
    }
    return true;
}

test "noExclusionsRunsTheIndexInOrder" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f: Failure = undefined;
    const sel = try select(arena.allocator(), INDEX, "# nothing excluded\n", "zig", "core", &f);
    try expect(eqNames(names(sel), &.{ "add.txt", "pow.txt", "pown.txt" }));
    try expectEqual(@as(usize, 0), sel.excluded.items.len);
}

test "portWideExclusionAppliesToEveryRunner" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f: Failure = undefined;
    for ([_][]const u8{ "core", "wrapper" }) |runner| {
        const sel = try select(arena.allocator(), INDEX, "zig  pow.txt  still on D38; remove at the D48 switch\n", "zig", runner, &f);
        try expect(eqNames(names(sel), &.{ "add.txt", "pown.txt" }));
        try expect(std.mem.eql(u8, sel.excluded.items[0].reason, "still on D38; remove at the D48 switch"));
    }
}

test "runnerExclusionAppliesToThatRunnerOnly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f: Failure = undefined;
    const ex = "zig:wrapper pown.txt not exposed on the wrapper\n";
    try expect(eqNames(names(try select(arena.allocator(), INDEX, ex, "zig", "wrapper", &f)), &.{ "add.txt", "pow.txt" }));
    try expect(eqNames(names(try select(arena.allocator(), INDEX, ex, "zig", "core", &f)), &.{ "add.txt", "pow.txt", "pown.txt" }));
}

test "otherPortsLinesAreIgnored" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f: Failure = undefined;
    const ex = "kotlin pow.txt a Kotlin reason\nzigzag pow.txt a prefix of our name is another port\nc gone.txt another port's stale line is not ours to report\n";
    try expect(eqNames(names(try select(arena.allocator(), INDEX, ex, "zig", "core", &f)), &.{ "add.txt", "pow.txt", "pown.txt" }));
}

test "staleExclusionFails" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f: Failure = undefined;
    try std.testing.expectError(error.NativeCorpus, select(arena.allocator(), INDEX, "# comment\nzig gone.txt removed long ago\n", "zig", "core", &f));
    try expectEqual(FailureKind.stale_exclusion, f.kind);
    try expectEqual(@as(usize, 2), f.line);
    try expect(std.mem.eql(u8, f.file, "gone.txt"));
}

test "exclusionWithoutReasonFails" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f: Failure = undefined;
    try std.testing.expectError(error.NativeCorpus, select(arena.allocator(), INDEX, "zig:core pow.txt\n", "zig", "core", &f));
    try expectEqual(FailureKind.missing_reason, f.kind);
    try expectEqual(@as(usize, 1), f.line);
}

test "realIndexLoadsAndEveryFileExists" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    const sel = selection(a, threaded.io(), "resources/rosetta", "core");
    var found = false;
    for (sel.run.items) |f| {
        if (std.mem.eql(u8, f, "transcendental_pown.txt")) found = true;
    }
    try std.testing.expect(found);
}
