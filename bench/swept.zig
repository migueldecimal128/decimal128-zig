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
// headline is the min over reps (throughput). ns/op = total_ns / (passes * 4096).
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

const reps = 7;
const MAX_FILE: usize = 32 * 1024 * 1024;

fn nowNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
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
// only the wide-path bands.
const BANDS_GEN = [_][]const u8{ "SQ", "NQ", "OQ", "FQ", "CP", "WP", "XP", "CD", "WD", "XD", "ET", "PT" };
const BANDS_FIN = [_][]const u8{ "MIX", "CP", "WP", "CD", "WD", "ET", "PT" };
const BANDS_MAX = [_][]const u8{ "SQ", "OQ", "FQ", "XP", "XD" };

fn profileBands(profile: []const u8) []const []const u8 {
    if (std.mem.eql(u8, profile, "P-gen")) return &BANDS_GEN;
    if (std.mem.eql(u8, profile, "P-fin")) return &BANDS_FIN;
    if (std.mem.eql(u8, profile, "P-max")) return &BANDS_MAX;
    std.debug.panic("unknown SWEPT_PROFILE '{s}' (expect P-gen|P-fin|P-max)", .{profile});
}

// A band's op category (BenchmarkMatrix.md): the alignment/MIX bands feed both
// add and sub, CP/WP/XP feed mul, the rest feed div.
const Cat = enum { addsub, mul, div };
fn bandCat(name: []const u8) Cat {
    for ([_][]const u8{ "SQ", "NQ", "OQ", "FQ", "MIX" }) |b| {
        if (std.mem.eql(u8, b, name)) return .addsub;
    }
    for ([_][]const u8{ "CP", "WP", "XP" }) |b| {
        if (std.mem.eql(u8, b, name)) return .mul;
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

// ns/op swept over the whole band. One warmup sweep sets the pass count targeting
// ~30 ms/measurement; min over reps. doNotOptimizeAway(&sink) every op prevents
// whole-loop elision (the operands already reload from the arrays, defeating LICM).
fn nsSwept(op: Op, band: Band) f64 {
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

    var best: f64 = std.math.floatMax(f64);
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
        const v = @as(f64, @floatFromInt(dt)) / @as(f64, @floatFromInt(passes * n));
        if (v < best) best = v;
    }
    return best;
}

pub fn main() void {
    const a = std.heap.page_allocator;
    var threaded: std.Io.Threaded = .init(a, .{});
    const io = threaded.io();

    const profile: []const u8 = if (std.c.getenv("SWEPT_PROFILE")) |p| std.mem.span(p) else "P-gen";

    const stdout = std.debug.print;
    stdout("== decimal128-zig swept (ns/op, _tte, 4096-avg {s}; min over reps) ==\n", .{profile});
    stdout("op   band     ns/op\n", .{});

    // Each band's category fixes which op(s) it feeds; the alignment/MIX bands
    // feed both add and sub off one load.
    for (profileBands(profile)) |name| {
        const band = loadBand(a, io, profile, name);
        switch (bandCat(name)) {
            .addsub => {
                stdout("add  {s}    {d:6.2}\n", .{ name, nsSwept(.add, band) });
                stdout("sub  {s}    {d:6.2}\n", .{ name, nsSwept(.sub, band) });
            },
            .mul => stdout("mul  {s}    {d:6.2}\n", .{ name, nsSwept(.mul, band) }),
            .div => stdout("div  {s}    {d:6.2}\n", .{ name, nsSwept(.div, band) }),
        }
    }
}
