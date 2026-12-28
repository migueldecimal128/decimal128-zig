// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Rosetta — the shared report and count check (RosettaHarnessAlignmentWorkOrder.md
//! R-3, R-4), plus reading one corpus file into the cases a runner runs.
//!
//! Each runner runs one test per source. Each prints, per file and (except
//! native) once for the source:
//!
//!   ROSETTA <port> <runner> <source> <file> cases=<n> passed=<n> skipped=<n> failed=<n>
//!   ROSETTA <port> <runner> <source> TOTAL cases=<n> passed=<n> skipped=<n> failed=<n>
//!   ROSETTA-SKIP <port> <runner> <source> <count> <reason-tag>
//!
//! and checks each file against its expected.tsv row: cases and skipped must be
//! exactly the expected values, and no case may fail. A file run without a row,
//! or a row of this runner and source never run, is a mismatch too.

const std = @import("std");
const cse = @import("case.zig");
const Case = cse.Case;
const parsers = @import("parsers.zig");
const shared = @import("shared.zig");

const MAX_FILE: usize = 32 * 1024 * 1024;

/// The cases `runner` runs from one corpus file, minus its runner.exclude tokens.
pub fn cases(a: std.mem.Allocator, io: std.Io, runner: []const u8, source: []const u8, file: []const u8) []const Case {
    const path = std.fmt.allocPrint(a, "{s}/{s}/{s}", .{ shared.CORPUS_DIR, source, file }) catch @panic("oom");
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(MAX_FILE)) catch |e|
        std.debug.panic("cannot read {s}: {s}", .{ path, @errorName(e) });
    var all = std.ArrayList(Case).empty;
    if (std.mem.eql(u8, source, "dectest")) {
        parsers.parseDectest(a, text, &all);
    } else if (std.mem.eql(u8, source, "fptest")) {
        parsers.parseFptest(a, text, &all);
    } else if (std.mem.eql(u8, source, "intel")) {
        parsers.parseIntel(a, text, &all);
    } else {
        parsers.parseNative(a, text, file, &all);
    }
    var out = std.ArrayList(Case).empty;
    for (all.items) |c| {
        if (!shared.excludes(runner, source, c.token)) out.append(a, c) catch @panic("oom");
    }
    return out.items;
}

/// Cairo lines are parsed and run in batches of this many (CairoVectorsWorkOrder.md
/// §3.1), so a file's cases never sit in memory together.
pub const CAIRO_BATCH: usize = 8192;
const MAX_CAIRO_FILE: usize = 128 * 1024 * 1024;

/// One cairo file, read whole, handed out a batch of parsed cases at a time
/// (minus the runner's runner.exclude tokens). Each batch is allocated in the
/// caller's per-batch allocator, which the caller resets between batches.
pub const CairoReader = struct {
    runner: []const u8,
    text: []const u8,
    pos: usize = 0,

    pub fn init(a: std.mem.Allocator, io: std.Io, runner: []const u8, file: []const u8) CairoReader {
        const path = std.fmt.allocPrint(a, "{s}/cairo/{s}", .{ shared.CORPUS_DIR, file }) catch @panic("oom");
        const text = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(MAX_CAIRO_FILE)) catch |e|
            std.debug.panic("cannot read {s}: {s}", .{ path, @errorName(e) });
        return .{ .runner = runner, .text = text };
    }

    /// The next batch's cases, allocated in `ba`, or null at the end of the file.
    pub fn next(self: *CairoReader, ba: std.mem.Allocator) ?[]const Case {
        if (self.pos >= self.text.len) return null;
        var end = self.pos;
        var n: usize = 0;
        while ((end < self.text.len) and (n < CAIRO_BATCH)) : (n += 1) {
            end = if (std.mem.indexOfScalarPos(u8, self.text, end, '\n')) |nl| nl + 1 else self.text.len;
        }
        var all = std.ArrayList(Case).empty;
        parsers.parseFptestSource(ba, self.text[self.pos..end], &all, .Cairo);
        self.pos = end;
        var out = std.ArrayList(Case).empty;
        for (all.items) |c| {
            if (!shared.excludes(self.runner, "cairo", c.token)) out.append(ba, c) catch @panic("oom");
        }
        return out.items;
    }
};

pub const Report = struct {
    a: std.mem.Allocator,
    runner: []const u8,
    source: []const u8,
    mismatches: std.ArrayList([]const u8) = .empty,
    reported: std.ArrayList([]const u8) = .empty,
    reasons: std.StringArrayHashMapUnmanaged(u64) = .empty,
    failures: std.ArrayList([]const u8) = .empty,
    cases: u64 = 0,
    passed: u64 = 0,
    skipped: u64 = 0,
    failed: u64 = 0,

    pub fn init(a: std.mem.Allocator, runner: []const u8, source: []const u8) Report {
        var r = Report{ .a = a, .runner = runner, .source = source };
        for (shared.errors()) |e| r.mismatch("shared data: {s}", .{e});
        return r;
    }

    /// Print one report line. With ROSETTA_REPORT_DIR set (CI), the line is
    /// appended to <dir>/<port>-<runner>-<source>.txt instead of going to
    /// stderr: opened, written whole and closed, so that runners in parallel
    /// never split a line. The CI step prints the totals and problems from
    /// those files.
    fn emit(self: *const Report, comptime fmt: []const u8, args: anytype) void {
        const line = std.fmt.allocPrint(self.a, fmt, args) catch @panic("oom");
        const dir = std.testing.environ.getAlloc(self.a, "ROSETTA_REPORT_DIR") catch "";
        if (dir.len != 0) {
            const path = std.fmt.allocPrint(self.a, "{s}/{s}-{s}-{s}.txt", .{ dir, shared.PORT, self.runner, self.source }) catch @panic("oom");
            appendLine(path, line) catch |err| {
                std.debug.print("rosetta: cannot append to {s}: {s}\n", .{ path, @errorName(err) });
                std.debug.print("{s}", .{line});
                return;
            };
            return;
        }
        std.debug.print("{s}", .{line});
    }

    /// Append `line` to the file at `path` in one write. std.Io has no
    /// append-mode open, so the file is held under an exclusive lock from
    /// the open, and the line written at its end, before it is closed.
    fn appendLine(path: []const u8, line: []const u8) !void {
        const io = std.testing.io;
        // .read: on Windows the length query needs read access (FILE_READ_ATTRIBUTES).
        const f = try std.Io.Dir.cwd().createFile(io, path, .{ .read = true, .truncate = false, .lock = .exclusive });
        defer f.close(io);
        try f.writePositionalAll(io, line, try f.length(io));
    }

    fn mismatch(self: *Report, comptime fmt: []const u8, args: anytype) void {
        self.mismatches.append(self.a, std.fmt.allocPrint(self.a, fmt, args) catch "oom") catch {};
    }

    /// Record and print one file's outcome, and check it against expected.tsv.
    pub fn file(
        self: *Report,
        name: []const u8,
        passed: u64,
        skipped: u64,
        failed: u64,
        reasons: *const std.StringArrayHashMapUnmanaged(u64),
        failures: []const []const u8,
    ) void {
        const c = passed + skipped + failed;
        self.emit("ROSETTA {s} {s} {s} {s} cases={d} passed={d} skipped={d} failed={d}\n", .{ shared.PORT, self.runner, self.source, name, c, passed, skipped, failed });
        self.cases += c;
        self.passed += passed;
        self.skipped += skipped;
        self.failed += failed;
        var it = reasons.iterator();
        while (it.next()) |e| {
            if (e.value_ptr.* == 0) continue;
            const gop = self.reasons.getOrPut(self.a, e.key_ptr.*) catch @panic("oom");
            if (!gop.found_existing) gop.value_ptr.* = 0;
            gop.value_ptr.* += e.value_ptr.*;
        }
        self.failures.appendSlice(self.a, failures) catch @panic("oom");
        self.reported.append(self.a, name) catch @panic("oom");
        if (shared.expected(self.runner, self.source, name)) |want| {
            if (want.cases != c or want.skipped != skipped) {
                self.mismatch("{s}: cases={d} skipped={d}, expected cases={d} skipped={d}", .{ name, c, skipped, want.cases, want.skipped });
            }
        } else {
            self.mismatch("{s}: ran, but expected.tsv has no {s} {s} {s} row", .{ name, shared.PORT, self.runner, self.source });
        }
    }

    /// Print the source total and its skip reasons; every expected row of this
    /// runner and source must have been reported.
    pub fn finish(self: *Report) void {
        self.emit("ROSETTA {s} {s} {s} TOTAL cases={d} passed={d} skipped={d} failed={d}\n", .{ shared.PORT, self.runner, self.source, self.cases, self.passed, self.skipped, self.failed });
        const Ctx = struct {
            keys: [][]const u8,
            pub fn lessThan(ctx: @This(), x: usize, y: usize) bool {
                return std.mem.lessThan(u8, ctx.keys[x], ctx.keys[y]);
            }
        };
        self.reasons.sort(Ctx{ .keys = self.reasons.keys() });
        var it = self.reasons.iterator();
        while (it.next()) |e| {
            self.emit("ROSETTA-SKIP {s} {s} {s} {d} {s}\n", .{ shared.PORT, self.runner, self.source, e.value_ptr.*, e.key_ptr.* });
        }
        self.checkRows(self.reported.items);
    }

    /// Every expected.tsv row of this runner and source is in `files`, and each
    /// of `files` has a row.
    pub fn checkRows(self: *Report, files: []const []const u8) void {
        for (files) |f| {
            if (shared.expected(self.runner, self.source, f) == null) {
                self.mismatch("{s}: selected, but expected.tsv has no {s} {s} {s} row", .{ f, shared.PORT, self.runner, self.source });
            }
        }
        const rows = shared.expectedRows(self.runner, self.source, self.a);
        for (rows) |r| {
            var found = false;
            for (files) |f| {
                if (std.mem.eql(u8, f, r)) found = true;
            }
            if (!found) self.mismatch("expected.tsv row never run: {s} {s} {s}", .{ self.runner, self.source, r });
        }
        if (rows.len == 0) self.mismatch("expected.tsv has no {s} {s} {s} rows", .{ shared.PORT, self.runner, self.source });
    }

    /// The selection verdict: no file/row mismatches (no cases need have run).
    pub fn checkRowsOnly(self: *const Report) !void {
        for (self.mismatches.items) |m| {
            self.emit("ROSETTA-MISMATCH {s} {s} {s} {s}\n", .{ shared.PORT, self.runner, self.source, m });
        }
        if (self.mismatches.items.len != 0) return error.RosettaExpectedMismatch;
    }

    /// The test-side verdict: cases ran, no failures, no count mismatches.
    pub fn check(self: *const Report) !void {
        for (self.mismatches.items) |m| {
            self.emit("ROSETTA-MISMATCH {s} {s} {s} {s}\n", .{ shared.PORT, self.runner, self.source, m });
        }
        if (self.failed != 0) {
            for (self.failures.items) |f| std.debug.print("----\n{s}\n", .{f});
            std.debug.print("{s} {s}: {d} Rosetta cases failed\n", .{ self.runner, self.source, self.failed });
            return error.RosettaFailures;
        }
        if (self.cases == 0) return error.RosettaNoCases;
        if (self.mismatches.items.len != 0) return error.RosettaExpectedMismatch;
    }
};
