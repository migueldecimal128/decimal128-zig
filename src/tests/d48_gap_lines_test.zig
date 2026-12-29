// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! D48 gap lines (D48ZigWorkOrder.md Phase 0b / 4; Swift TestD48GapLines, C
//! test_d48_gap_lines, Rust d48_gap_lines.rs). The D48 files in resources/rosetta/native
//! comment out each line the D48 configuration doesn't get right, recording the
//! reference D48 answer:
//!   // gap: <line with the correct result> | d48: <D48 result>
//!   // pow-cohort: ...   // compound-1+x: ...   (punchlist bugs, same note shape)
//! Zig has no D48: every transcendental function is computed in multiple precision as
//! Go's math/decimal computes them (multi_precision_elementary.zig), correctly rounded.
//! So on every such line Zig must give the line's own result, the correct one (bitwise:
//! value and cohort), and never the D48 answer.

const std = @import("std");
const Round = @import("../core/round.zig").Round;
const d = @import("../core/d128.zig");
const D128 = d.D128;
const d128_parse = @import("../core/d128_parse.zig").d128_parse;
const printm = @import("../core/d128_print.zig");
const expm = @import("../core/d128_exp.zig");
const logm = @import("../core/d128_log.zig");
const lp1m = @import("../core/d128_logp1_expm1.zig");
const powm = @import("../core/d128_pow.zig");
const pownm = @import("../core/d128_pown.zig");
const rootnm = @import("../core/d128_rootn.zig");
const compoundm = @import("../core/d128_compound.zig");

const NATIVE_DIR = "resources/rosetta/native";
const MAX_FILE: usize = 32 * 1024 * 1024;
const TAGS = [_][]const u8{ "gap", "pow-cohort", "compound-1+x" };

fn mode(name: []const u8) Round {
    if (std.mem.eql(u8, name, "TIES_TO_EVEN")) return Round.ROUND_TIES_TO_EVEN;
    if (std.mem.eql(u8, name, "TIES_TO_AWAY")) return Round.ROUND_TIES_TO_AWAY;
    if (std.mem.eql(u8, name, "TOWARD_ZERO")) return Round.ROUND_TOWARD_ZERO;
    if (std.mem.eql(u8, name, "TOWARD_POSITIVE")) return Round.ROUND_TOWARD_POSITIVE;
    if (std.mem.eql(u8, name, "TOWARD_NEGATIVE")) return Round.ROUND_TOWARD_NEGATIVE;
    if (std.mem.eql(u8, name, "AWAY_FROM_ZERO")) return Round.ROUND_AWAY_FROM_ZERO;
    if (std.mem.eql(u8, name, "05_UP")) return Round.ROUND_05_UP;
    std.debug.panic("unknown rounding {s}", .{name});
}

fn parse(s: []const u8) D128 {
    var v: D128 = undefined;
    if (!d128_parse(&v, s)) std.debug.panic("cannot parse {s}", .{s});
    return v;
}

fn int(s: []const u8) i64 {
    return std.fmt.parseInt(i64, s, 10) catch std.debug.panic("bad n {s}", .{s});
}

/// Run one native-dialect line's operation through the core `_rnd` entry.
fn evaluate(op: []const u8, rnd: Round, args: []const []const u8) D128 {
    const x = parse(args[0]);
    if (std.mem.eql(u8, op, "d128_exp_ctx")) return expm.d128_exp_rnd(x, rnd);
    if (std.mem.eql(u8, op, "d128_exp10_ctx")) return expm.d128_exp10_rnd(x, rnd);
    if (std.mem.eql(u8, op, "d128_log_ctx")) return logm.d128_log_rnd(x, rnd);
    if (std.mem.eql(u8, op, "d128_log10_ctx")) return logm.d128_log10_rnd(x, rnd);
    if (std.mem.eql(u8, op, "d128_logp1_ctx")) return lp1m.d128_logp1_rnd(x, rnd);
    if (std.mem.eql(u8, op, "d128_log2p1_ctx")) return lp1m.d128_log2p1_rnd(x, rnd);
    if (std.mem.eql(u8, op, "d128_log10p1_ctx")) return lp1m.d128_log10p1_rnd(x, rnd);
    if (std.mem.eql(u8, op, "d128_expm1_ctx")) return lp1m.d128_expm1_rnd(x, rnd);
    if (std.mem.eql(u8, op, "d128_exp10m1_ctx")) return lp1m.d128_exp10m1_rnd(x, rnd);
    if (std.mem.eql(u8, op, "d128_pow_ctx")) return powm.d128_pow_rnd(x, parse(args[1]), rnd);
    if (std.mem.eql(u8, op, "d128_pown_ctx")) return pownm.d128_pown_rnd(x, int(args[1]), rnd);
    if (std.mem.eql(u8, op, "d128_rootn_ctx")) return rootnm.d128_rootn_rnd(x, int(args[1]), rnd);
    if (std.mem.eql(u8, op, "d128_compound_ctx")) return compoundm.d128_compound_rnd(x, int(args[1]), rnd);
    std.debug.panic("unknown op {s}", .{op});
}

const FileResult = struct { counts: [TAGS.len]usize = .{ 0, 0, 0 }, diffs: usize = 0 };

fn checkFile(a: std.mem.Allocator, io: std.Io, file: []const u8) FileResult {
    const path = std.fmt.allocPrint(a, "{s}/{s}", .{ NATIVE_DIR, file }) catch @panic("oom");
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(MAX_FILE)) catch |e| std.debug.panic("cannot read {s}: {s}", .{ path, @errorName(e) });
    var r = FileResult{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (!std.mem.startsWith(u8, line, "// ")) continue;
        const rest = line[3..];
        const colon = std.mem.indexOfScalar(u8, rest, ':') orelse continue;
        const bar = std.mem.indexOf(u8, rest, " | d48: ") orelse continue;
        const tag = rest[0..colon];
        const ti = for (TAGS, 0..) |t, i| {
            if (std.mem.eql(u8, t, tag)) break i;
        } else continue;

        var body: [16][]const u8 = undefined;
        var nb: usize = 0;
        var it = std.mem.tokenizeAny(u8, rest[colon + 1 .. bar], " \t");
        while (it.next()) |t| : (nb += 1) {
            if (nb >= body.len) std.debug.panic("too many tokens: {s}", .{line});
            body[nb] = t;
        }
        const arrow = for (body[0..nb], 0..) |t, i| {
            if (std.mem.eql(u8, t, "->")) break i;
        } else std.debug.panic("no '->': {s}", .{line});
        if (arrow + 1 >= nb) std.debug.panic("bad note line: {s}", .{line});
        const wantText = body[arrow + 1];

        const got = evaluate(body[0], mode(body[1]), body[2..arrow]);
        r.counts[ti] += 1;
        const want = parse(wantText);
        if (!d.d128_bitwiseEQ(got, want)) {
            r.diffs += 1;
            if (r.diffs <= 20) {
                var buf: [64]u8 = undefined;
                const n = printm.d128_format(got, printm.FORMAT_AUTO, &buf);
                std.debug.print("    {s}: {s} | zig: {s}\n", .{ tag, rest[colon + 1 .. bar], buf[0..@intCast(n)] });
            }
        }
    }
    return r;
}

test "everyRecordedD48GapIsCorrect" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    const io = threaded.io();

    // Swift / C / Rust: gap 49 / 350 / 5. No pow-cohort lines: the 16 rootn ones are
    // active since RootnGeneralNWorkOrder.md, the 238 + 36 sweep / stress ones since
    // PowInexactCohortWorkOrder.md. The 1,330 compound-1+x
    // lines moved to transcendental_compound.txt (CompoundD48OnePlusXWorkOrder.md CX-6),
    // where they are active. transcendental_large_n.txt: 21 gap lines, the large-n
    // route's near-1 family (PownLargeNWorkOrder.md LN-6). transcendental_rootn_sweep.txt:
    // 54 gap lines, the general-n rootn route's near-1 family. transcendental_expm1.txt:
    // 3 gap lines, expm1's third-order residual (LogP1ExpM1WorkOrder.md §3).
    // transcendental_pow.txt: 16 gap lines, pow's huge-integer-y near-1 family
    // (PowHugeIntegerExponentWorkOrder.md Phase 0). 498 in all.
    const Expected = struct { file: []const u8, counts: [TAGS.len]usize };
    const expected = [_]Expected{
        .{ .file = "transcendental_sweep.txt", .counts = .{ 49, 0, 0 } },
        .{ .file = "transcendental_stress.txt", .counts = .{ 350, 0, 0 } },
        .{ .file = "transcendental_pown_rootn.txt", .counts = .{ 5, 0, 0 } },
        .{ .file = "transcendental_large_n.txt", .counts = .{ 21, 0, 0 } },
        .{ .file = "transcendental_rootn_sweep.txt", .counts = .{ 54, 0, 0 } },
        .{ .file = "transcendental_expm1.txt", .counts = .{ 3, 0, 0 } },
        .{ .file = "transcendental_pow.txt", .counts = .{ 16, 0, 0 } },
    };
    var total: usize = 0;
    var diffs: usize = 0;
    for (expected) |e| {
        const r = checkFile(a, io, e.file);
        std.debug.print("\n=== {s} recorded D48 gaps: gap {d}, pow-cohort {d}, compound-1+x {d}; {d} not correct ===\n", .{ e.file, r.counts[0], r.counts[1], r.counts[2], r.diffs });
        for (e.counts, r.counts, TAGS) |want, got, tag| {
            if (want != got) std.debug.panic("{s}: {s} line count {d}, expected {d}", .{ e.file, tag, got, want });
            total += got;
        }
        diffs += r.diffs;
    }
    try std.testing.expectEqual(@as(usize, 498), total);
    if (diffs != 0) {
        std.debug.print("{d} lines where Zig does not give the correct result\n", .{diffs});
        return error.D48GapLinesNotCorrect;
    }
}
