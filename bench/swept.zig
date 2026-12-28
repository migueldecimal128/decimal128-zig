// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Cross-port SWEPT microbenchmark for the Zig port (BenchmarkMatrix.md taxonomy).
//
// decimal128-zig averaged over a 4096-input operand distribution per op/band
// (bare `thru`), the headline methodology (www swept cross-port work order).
// Complements the fixed-operand best-case rows in bench/main.zig.
//
// Operands come from the shared string corpus decimal128-resources/swept/<profile>/
// (mounted at resources/), parsed ONCE outside the timed loop with the port's own
// D.parse — the SAME strings every port sweeps, so the numbers run over
// byte-identical operands (and identical to what the C bench sweeps). A band is a
// relation between the two operands: SQ/NQ/OQ/FQ (and P-fin's MIX) feed add AND
// sub, CP/WP/XP feed mul, CD/WD/XD/ET/PT feed div. Operators map to the flag-free
// `_tte` rung (the public add/subtract/multiply/divide). Folding/LICM is defeated
// by feeding the running result through std.mem.doNotOptimizeAway each op; the
// headline is the median over reps (throughput). ns/op = total_ns / (passes * 4096).
//
// The magnitude profile (BenchmarkMatrix.md §2.1) is chosen by the SWEPT_PROFILE
// env var — P-gen (default, all 12 bands), P-fin (financial 64-bit: MIX + CP/WP +
// CD/WD/ET/PT), or P-max (wide-path stress: SQ/OQ/FQ + XP + XD); each profile
// gates which bands are feasible, so the bench sweeps only that profile's set.
//
// Run from the port root (cwd must resolve resources/): zig build swept -Doptimize=ReleaseFast

const std = @import("std");
const decimal128 = @import("decimal128");
const D = decimal128.Decimal128;

const Io = std.Io;
const Dir = std.Io.Dir;

const reps = 15;
const MAX_FILE: usize = 32 * 1024 * 1024;

fn nowNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

// Median of the per-rep ns samples (sorts in place). Odd rep count (15) ⇒ a true single
// central order statistic (even branch = mean of two, fallback). Median (not min) is the cross-port estimator: it is
// robust to the one-sided right tail of scheduler/interrupt contamination without
// reporting an unachievable best case, and matches Google Benchmark's median aggregate.
fn median(xs: []f64) f64 {
    std.mem.sort(f64, xs, {}, std.sort.asc(f64));
    const m = xs.len / 2;
    return if (xs.len % 2 == 1) xs[m] else (xs[m - 1] + xs[m]) / 2.0;
}

fn parse(s: []const u8) D {
    return D.parse(s) orelse std.debug.panic("decimal128 parse failed: {s}", .{s});
}

const Op = enum { add, sub, mul, div };

inline fn apply(op: Op, a: D, b: D) D {
    return switch (op) {
        .add => a.add(b),
        .sub => a.subtract(b),
        .mul => a.multiply(b),
        .div => a.divide(b),
    };
}

const Band = struct { xs: []D, ys: []D };

// The band set feasible under each magnitude profile (BenchmarkMatrix.md §2.1;
// see decimal128-resources/swept/README.md). P-gen = all 12; P-fin folds add/sub
// into the single realistic MIX stream and drops the >19-digit XP/XD; P-max keeps
// only the wide-path bands. Add/sub alignment bands are sign-split dataset pairs
// (AddSubSignSplitWorkOrder): <band>_ss (same-sign) / <band>_os (opposite-sign),
// identical magnitudes; each runs on BOTH add and sub so every cell is one path.
// MIX stays blended by design (workload realism).
const BANDS_GEN = [_][]const u8{ "SQ_ss", "SQ_os", "NQ_ss", "NQ_os", "MQ_ss", "MQ_os", "OQ_ss", "OQ_os", "FQ_ss", "FQ_os", "CP", "WP", "XP", "CD", "WD", "XD", "ET", "PT" };
const BANDS_FIN = [_][]const u8{ "MIX", "CP", "WP", "CD", "WD", "ET", "PT" };
const BANDS_MAX = [_][]const u8{ "SQ_ss", "SQ_os", "OQ_ss", "OQ_os", "FQ_ss", "FQ_os", "XP", "XD" };
// FMA is regime-based (3-operand self+lhs*rhs): FN (near ⇒ Barrett), FF (far ⇒ fits-128).
const BANDS_FMA = [_][]const u8{ "FN", "FF" };

fn profileBands(profile: []const u8) []const []const u8 {
    if (std.mem.eql(u8, profile, "P-gen")) return &BANDS_GEN;
    if (std.mem.eql(u8, profile, "P-fin")) return &BANDS_FIN;
    if (std.mem.eql(u8, profile, "P-max")) return &BANDS_MAX;
    if (std.mem.eql(u8, profile, "FMA")) return &BANDS_FMA;
    std.debug.panic("unknown SWEPT_PROFILE '{s}' (expect P-gen|P-fin|P-max|FMA)", .{profile});
}

// A band's op category (BenchmarkMatrix.md): the alignment/MIX bands feed both
// add and sub, CP/WP/XP feed mul, FN/FF feed the ternary FMA, the rest feed div.
const Cat = enum { addsub, mul, div, fma };
fn bandCat(name: []const u8) Cat {
    // Sign-split add/sub datasets: "<band>_ss" / "<band>_os".
    for ([_][]const u8{ "SQ", "NQ", "MQ", "OQ", "FQ" }) |b| {
        if (std.mem.startsWith(u8, name, b)) return .addsub;
    }
    if (std.mem.eql(u8, name, "MIX")) return .addsub;
    for ([_][]const u8{ "CP", "WP", "XP" }) |b| {
        if (std.mem.eql(u8, b, name)) return .mul;
    }
    for ([_][]const u8{ "FN", "FF" }) |b| {
        if (std.mem.eql(u8, b, name)) return .fma;
    }
    return .div;
}

fn readFile(a: std.mem.Allocator, io: Io, path: []const u8) []const u8 {
    return Dir.cwd().readFileAlloc(io, path, a, .limited(MAX_FILE)) catch |e|
        std.debug.panic("cannot read {s}: {s}", .{ path, @errorName(e) });
}

// Load one band file: resources/swept/<profile>/<name>.txt. Two passes over the
// text (count data lines, then fill exact-size arrays) avoids ArrayList API churn.
// Comment (`#`) and blank lines are skipped; each data line is two space-separated
// canonical decimal strings.
fn loadBand(a: std.mem.Allocator, io: Io, profile: []const u8, name: []const u8) Band {
    const path = std.fmt.allocPrint(a, "resources/swept/{s}/{s}.txt", .{ profile, name }) catch @panic("oom");
    const text = readFile(a, io, path);

    var count: usize = 0;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0 or line[0] == '#') continue;
        count += 1;
    }

    const xs = a.alloc(D, count) catch @panic("oom");
    const ys = a.alloc(D, count) catch @panic("oom");
    var idx: usize = 0;
    it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0 or line[0] == '#') continue;
        var toks = std.mem.splitScalar(u8, line, ' ');
        const sx = toks.next() orelse std.debug.panic("{s}: missing x in {s}", .{ name, line });
        const sy = toks.next() orelse std.debug.panic("{s}: missing y in {s}", .{ name, line });
        xs[idx] = parse(sx);
        ys[idx] = parse(sy);
        idx += 1;
    }
    return .{ .xs = xs, .ys = ys };
}

const Band3 = struct { ss: []D, ls: []D, rs: []D };

// Load one FMA band file (3 space-separated canonical strings per line: self lhs
// rhs) into three exact-size arrays (two passes, as loadBand).
fn loadBand3(a: std.mem.Allocator, io: Io, profile: []const u8, name: []const u8) Band3 {
    const path = std.fmt.allocPrint(a, "resources/swept/{s}/{s}.txt", .{ profile, name }) catch @panic("oom");
    const text = readFile(a, io, path);

    var count: usize = 0;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0 or line[0] == '#') continue;
        count += 1;
    }

    const ss = a.alloc(D, count) catch @panic("oom");
    const ls = a.alloc(D, count) catch @panic("oom");
    const rs = a.alloc(D, count) catch @panic("oom");
    var idx: usize = 0;
    it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0 or line[0] == '#') continue;
        var toks = std.mem.splitScalar(u8, line, ' ');
        const s = toks.next() orelse std.debug.panic("{s}: missing self in {s}", .{ name, line });
        const l = toks.next() orelse std.debug.panic("{s}: missing lhs in {s}", .{ name, line });
        const r = toks.next() orelse std.debug.panic("{s}: missing rhs in {s}", .{ name, line });
        ss[idx] = parse(s);
        ls[idx] = parse(l);
        rs[idx] = parse(r);
        idx += 1;
    }
    return .{ .ss = ss, .ls = ls, .rs = rs };
}

// ns/op of the ternary FMA (self.addingProduct(lhs, rhs) = self + lhs*rhs) over
// the whole band, same calibrate + min-over-reps as nsSwept.
fn nsSweptFma(band: Band3) f64 {
    const n = band.ss.len;
    var sink: D = band.ss[0];

    var t0 = nowNs();
    {
        var i: usize = 0;
        while (i < n) : (i += 1) {
            sink = band.ss[i].addingProduct(band.ls[i], band.rs[i]);
            std.mem.doNotOptimizeAway(&sink);
        }
    }
    const one_sweep = @max(nowNs() - t0, 1);
    const passes: u64 = @max(1, 30_000_000 / one_sweep);

    var samples: [reps]f64 = undefined;
    var r: usize = 0;
    while (r < reps) : (r += 1) {
        t0 = nowNs();
        var p: u64 = 0;
        while (p < passes) : (p += 1) {
            var i: usize = 0;
            while (i < n) : (i += 1) {
                sink = band.ss[i].addingProduct(band.ls[i], band.rs[i]);
                std.mem.doNotOptimizeAway(&sink);
            }
        }
        const dt = nowNs() - t0;
        std.mem.doNotOptimizeAway(&sink);
        samples[r] = @as(f64, @floatFromInt(dt)) / @as(f64, @floatFromInt(passes * n));
    }
    return median(samples[0..]);
}

// ns/op swept over the whole band. One warmup sweep sets the pass count targeting
// ~30 ms/measurement; median over reps. doNotOptimizeAway(&sink) every op prevents
// whole-loop elision (the operands already reload from the arrays, defeating LICM).
// `op` is comptime so the per-band call monomorphizes to a dedicated straight-line
// loop (no runtime switch, no pointer-merge result round-trip through the shared tail).
fn nsSwept(comptime op: Op, band: Band) f64 {
    const n = band.xs.len;
    var sink: D = band.xs[0];

    // warmup + calibrate: time one sweep, size the pass count from it.
    var t0 = nowNs();
    {
        var i: usize = 0;
        while (i < n) : (i += 1) {
            sink = apply(op, band.xs[i], band.ys[i]);
            std.mem.doNotOptimizeAway(&sink);
        }
    }
    const one_sweep = @max(nowNs() - t0, 1);
    const passes: u64 = @max(1, 30_000_000 / one_sweep);

    var samples: [reps]f64 = undefined;
    var r: usize = 0;
    while (r < reps) : (r += 1) {
        t0 = nowNs();
        var p: u64 = 0;
        while (p < passes) : (p += 1) {
            var i: usize = 0;
            while (i < n) : (i += 1) {
                sink = apply(op, band.xs[i], band.ys[i]);
                std.mem.doNotOptimizeAway(&sink);
            }
        }
        const dt = nowNs() - t0;
        std.mem.doNotOptimizeAway(&sink);
        samples[r] = @as(f64, @floatFromInt(dt)) / @as(f64, @floatFromInt(passes * n));
    }
    return median(samples[0..]);
}

// Emit one store row. With SWEPT_JSONL set, a `results.zig.jsonl`-shaped JSON line
// (the op-benchmark store ingests it directly); otherwise the readable human row.
// zig is d128-only (no decimal peer).
fn emit(jsonl: bool, run: []const u8, op: []const u8, cat: []const u8, profile: []const u8, ns: f64) void {
    if (jsonl) {
        std.debug.print(
            "{{\"lang\":\"zig\",\"impl\":\"d128\",\"op\":\"{s}\",\"cat\":\"{s}\",\"profile\":\"{s}\"," ++
                "\"arch\":\"arm64\",\"mode\":\"thru\",\"ns\":{d:.2},\"run\":\"{s}\"}}\n",
            .{ op, cat, profile, ns, run },
        );
    } else {
        std.debug.print("{s}  {s:<4} {d:6.2}\n", .{ op, cat, ns });
    }
}

pub fn main() void {
    const a = std.heap.page_allocator;
    var threaded: std.Io.Threaded = .init(a, .{});
    const io = threaded.io();

    const profile: []const u8 = if (std.c.getenv("SWEPT_PROFILE")) |p| std.mem.span(p) else "P-gen";
    const jsonl = std.c.getenv("SWEPT_JSONL") != null;
    const run: []const u8 = if (std.c.getenv("SWEPT_RUN")) |p| std.mem.span(p) else "Rzgsw2";

    if (!jsonl) {
        std.debug.print("== decimal128-zig swept (ns/op, _tte, 4096-avg {s}; median over reps) ==\n", .{profile});
        std.debug.print("op   band     ns/op\n", .{});
    }

    // Each band's category fixes which op(s) it feeds; the alignment/MIX bands
    // feed both add and sub off one load.
    for (profileBands(profile)) |name| {
        if (bandCat(name) == .fma) {
            const b3 = loadBand3(a, io, profile, name);
            emit(jsonl, run, "fma", name, profile, nsSweptFma(b3));
            continue;
        }
        const band = loadBand(a, io, profile, name);
        // Store cat = band file name minus the underscore ("SQ_ss" -> "SQss").
        var catBuf: [8]u8 = undefined;
        var catLen: usize = 0;
        for (name) |ch| {
            if (ch != '_') {
                catBuf[catLen] = ch;
                catLen += 1;
            }
        }
        const cat = catBuf[0..catLen];
        switch (bandCat(name)) {
            .addsub => {
                emit(jsonl, run, "add", cat, profile, nsSwept(.add, band));
                emit(jsonl, run, "sub", cat, profile, nsSwept(.sub, band));
            },
            .mul => emit(jsonl, run, "mul", cat, profile, nsSwept(.mul, band)),
            .div => emit(jsonl, run, "div", cat, profile, nsSwept(.div, band)),
            .fma => unreachable,
        }
    }
}
