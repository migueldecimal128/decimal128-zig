//! Rosetta — the shared run set (RosettaHarnessAlignmentWorkOrder.md R-1..R-3).
//!
//! What this harness runs from the dectest, fptest and Intel corpora is data in
//! the resources submodule (resources/rosetta), read here, not tables in this
//! port:
//!
//!   files.index      the corpus files
//!   <source>.map     scope filters + operator include (-> canonical op) / exclude
//!   <source>.skip    per-line skips, each with a reason tag
//!   runner.exclude   operators one port's runner does not run
//!   expected.tsv     exact cases / skipped per port x runner x source x file
//!
//! The only local table is CANONICAL below: canonical op name -> this harness's
//! dispatch token (Zig dispatches on strings, as Rust does). An include value
//! missing from it is a load error; coverage_test checks every token it names
//! has a dispatch arm. The data loads once (`get`), into the page allocator for
//! the process lifetime; Zig's test runner is single-threaded. A load error
//! never panics here: the data is then empty, every count check fails, and
//! coverage_test names the error.

const std = @import("std");
const cse = @import("case.zig");
const Case = cse.Case;

pub const PORT = "zig";
pub const CORPUS_DIR = "resources/rosetta";
pub const MAPPED_SOURCES = [_][]const u8{ "dectest", "fptest", "intel", "cairo" };

pub const Pair = struct { []const u8, []const u8 };

/// Canonical op name -> this harness's dispatch token.
pub const CANONICAL = [_]Pair{
    .{ "d128_abs", "abs" },
    .{ "d128_add_ctx", "add" },
    .{ "d128_apply_ctx", "apply" },
    .{ "d128_compareSignaling_ctx", "comparesig" },
    .{ "d128_compareTotal", "comparetotal" },
    .{ "d128_compareTotalMag", "comparetotmag" },
    .{ "d128_compare_ctx", "compare" },
    .{ "d128_copy", "copy" },
    .{ "d128_copySign", "copysign" },
    .{ "d128_divideInteger_ctx", "divideint" },
    .{ "d128_divide_ctx", "divide" },
    .{ "d128_exp10_ctx", "exp10" },
    .{ "d128_exp_ctx", "exp" },
    .{ "d128_expm1_ctx", "expm1" },
    .{ "d128_fma_ctx", "fma" },
    // Cairo `*-`, the fused a*b - c. Test-only: not a core or wrapper entry
    // point; the arms compose it from fma (CairoVectorsWorkOrder.md C-4, D-1).
    .{ "d128_fms_ctx", "fms" },
    .{ "d128_fromInt64", "from_int64" },
    .{ "d128_fromUInt64", "from_uint64" },
    .{ "d128_ieeeClass", "ieeeclass" },
    .{ "d128_isEqual_ctx", "isequal" },
    .{ "d128_isFinite", "isfinite" },
    .{ "d128_isGreaterEqualSignaling_ctx", "sig_greater_equal" },
    .{ "d128_isGreaterEqual_ctx", "isgreaterequal" },
    .{ "d128_isGreaterSignaling_ctx", "sig_greater" },
    .{ "d128_isGreaterUnorderedSignaling_ctx", "sig_greater_unordered" },
    .{ "d128_isGreaterUnordered_ctx", "isgreaterunordered" },
    .{ "d128_isGreater_ctx", "isgreater" },
    .{ "d128_isInf", "isinf" },
    .{ "d128_isLessEqualSignaling_ctx", "sig_less_equal" },
    .{ "d128_isLessEqual_ctx", "islessequal" },
    .{ "d128_isLessSignaling_ctx", "sig_less" },
    .{ "d128_isLessUnorderedSignaling_ctx", "sig_less_unordered" },
    .{ "d128_isLessUnordered_ctx", "islessunordered" },
    .{ "d128_isLess_ctx", "isless" },
    .{ "d128_isNaN", "isnan" },
    .{ "d128_isNormal", "isnormal" },
    .{ "d128_isNotEqual_ctx", "isnotequal" },
    .{ "d128_isNotGreaterSignaling_ctx", "sig_not_greater" },
    .{ "d128_isNotGreater_ctx", "isnotgreater" },
    .{ "d128_isNotLessSignaling_ctx", "sig_not_less" },
    .{ "d128_isNotLess_ctx", "isnotless" },
    .{ "d128_isOrdered_ctx", "isordered" },
    .{ "d128_isSignaling", "issignaling" },
    .{ "d128_isSigned", "issigned" },
    .{ "d128_isSubnormal", "issubnormal" },
    .{ "d128_isUnordered_ctx", "isunordered" },
    .{ "d128_isZero", "iszero" },
    .{ "d128_ln_ctx", "ln" },
    .{ "d128_lnp1_ctx", "lnp1" },
    .{ "d128_log10_ctx", "log10" },
    .{ "d128_logB_ctxnull", "logb" },
    .{ "d128_maximumMagnitudeNumber_ctx", "maxmag" },
    .{ "d128_maximumNumber_ctx", "max" },
    .{ "d128_minimumMagnitudeNumber_ctx", "minmag" },
    .{ "d128_minimumNumber_ctx", "min" },
    .{ "d128_multiply_ctx", "multiply" },
    .{ "d128_negate", "minus" },
    .{ "d128_nextDown_ctxnull", "nextminus" },
    .{ "d128_nextUp_ctxnull", "nextplus" },
    .{ "d128_parse_ctx", "parse_ctx" },
    .{ "d128_pow_ctx", "pow" },
    .{ "d128_quantexp", "quantexp" },
    .{ "d128_quantize_ctx", "quantize" },
    .{ "d128_remainderNear_ctx", "remaindernear" },
    .{ "d128_remainderTrunc_ctx", "remainder" },
    .{ "d128_roundToIntegralSignalInexact", "tointegralx" },
    .{ "d128_roundToIntegral_ctx", "round_integral_mode" },
    .{ "d128_round_integral_nearest_away", "round_integral_nearest_away" },
    .{ "d128_round_integral_nearest_even", "round_integral_nearest_even" },
    .{ "d128_round_integral_negative", "round_integral_negative" },
    .{ "d128_round_integral_positive", "round_integral_positive" },
    .{ "d128_round_integral_zero", "round_integral_zero" },
    .{ "d128_sameQuantum", "samequantum" },
    .{ "d128_scaleB_ctxnull", "scaleb" },
    .{ "d128_sqrt_ctx", "sqrt" },
    .{ "d128_stripTrailingZeros", "reduce" },
    .{ "d128_subtract_ctx", "subtract" },
    .{ "d128_toEngString", "toeng" },
    .{ "d128_toInt64SignalInexact_ctx", "to_int64_xmode" },
    .{ "d128_toString", "tosci" },
    .{ "d128_to_int64_ceil", "to_int64_ceil" },
    .{ "d128_to_int64_floor", "to_int64_floor" },
    .{ "d128_to_int64_int", "to_int64_int" },
    .{ "d128_to_int64_rnint", "to_int64_rnint" },
    .{ "d128_to_int64_rninta", "to_int64_rninta" },
    .{ "d128_to_int64_xceil", "to_int64_xceil" },
    .{ "d128_to_int64_xfloor", "to_int64_xfloor" },
    .{ "d128_to_int64_xint", "to_int64_xint" },
    .{ "d128_to_int64_xrnint", "to_int64_xrnint" },
    .{ "d128_to_int64_xrninta", "to_int64_xrninta" },
    .{ "d128_to_uint64_ceil", "to_uint64_ceil" },
    .{ "d128_to_uint64_floor", "to_uint64_floor" },
    .{ "d128_to_uint64_int", "to_uint64_int" },
    .{ "d128_to_uint64_rnint", "to_uint64_rnint" },
    .{ "d128_to_uint64_rninta", "to_uint64_rninta" },
    .{ "d128_to_uint64_xceil", "to_uint64_xceil" },
    .{ "d128_to_uint64_xfloor", "to_uint64_xfloor" },
    .{ "d128_to_uint64_xint", "to_uint64_xint" },
    .{ "d128_to_uint64_xrnint", "to_uint64_xrnint" },
    .{ "d128_to_uint64_xrninta", "to_uint64_xrninta" },
    .{ "d128_totalOrder", "totalorder" },
    .{ "d128_totalOrderMag", "totalordermag" },
};

const StrMap = std.StringHashMapUnmanaged([]const u8);

pub const SourceMap = struct {
    scope: StrMap = .empty,
    include: StrMap = .empty, // corpus token -> canonical op name
    exclude: StrMap = .empty,
};

const AttrSkip = struct { tag: []const u8, ops: []const u8, attribute: []const u8 };

const Skips = struct {
    lines: StrMap = .empty, // exact trimmed line -> reason tag
    attrs: std.ArrayList(AttrSkip) = .empty,
};

const RunnerExclusion = struct { port: []const u8, runner: []const u8, source: []const u8, token: []const u8 };

pub const Expected = struct { cases: u64, skipped: u64 };

const ExpectedRow = struct { runner: []const u8, source: []const u8, file: []const u8, want: Expected };

pub const Data = struct {
    files: [MAPPED_SOURCES.len]std.ArrayList([]const u8) = @splat(.empty),
    maps: [MAPPED_SOURCES.len]SourceMap = @splat(.{}),
    skips: [MAPPED_SOURCES.len]Skips = @splat(.{}),
    runner_exclusions: std.ArrayList(RunnerExclusion) = .empty,
    expected: std.ArrayList(ExpectedRow) = .empty, // this port's rows, in row order
    errors: std.ArrayList([]const u8) = .empty,
};

var loaded: ?Data = null;

/// The shared data, loaded on first use.
pub fn get() *const Data {
    if (loaded == null) loaded = load();
    return &loaded.?;
}

fn sourceIndex(source: []const u8) ?usize {
    for (MAPPED_SOURCES, 0..) |s, i| {
        if (std.mem.eql(u8, s, source)) return i;
    }
    return null;
}

fn eq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

// MARK: - Access

pub fn errors() []const []const u8 {
    return get().errors.items;
}

pub fn files(source: []const u8) []const []const u8 {
    const i = sourceIndex(source) orelse return &.{};
    return get().files[i].items;
}

pub fn map(source: []const u8) ?*const SourceMap {
    const i = sourceIndex(source) orelse return null;
    return &get().maps[i];
}

pub fn scope(source: []const u8, rule: []const u8) ?[]const u8 {
    const m = map(source) orelse return null;
    return m.scope.get(rule);
}

/// This harness's dispatch token for a canonical op name.
pub fn tokenForCanonical(canonical: []const u8) ?[]const u8 {
    for (CANONICAL) |p| {
        if (eq(p[0], canonical)) return p[1];
    }
    return null;
}

/// The dispatch token for an included corpus token of `source`, or null when
/// the token is excluded, out of scope or undecided.
pub fn opFor(source: []const u8, token: []const u8) ?[]const u8 {
    const m = map(source) orelse return null;
    const canonical = m.include.get(token) orelse return null;
    return tokenForCanonical(canonical);
}

/// True iff this port's `runner` does not run `token` of `source` (native: a
/// canonical op name).
pub fn excludes(runner: []const u8, source: []const u8, token: []const u8) bool {
    for (get().runner_exclusions.items) |e| {
        if (eq(e.port, PORT) and eq(e.source, source) and eq(e.token, token) and
            (e.runner.len == 0 or eq(e.runner, runner))) return true;
    }
    return false;
}

pub fn expected(runner: []const u8, source: []const u8, file: []const u8) ?Expected {
    for (get().expected.items) |r| {
        if (eq(r.runner, runner) and eq(r.source, source) and eq(r.file, file)) return r.want;
    }
    return null;
}

/// The expected.tsv rows (this port) for runner / source, in row order.
pub fn expectedRows(runner: []const u8, source: []const u8, a: std.mem.Allocator) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (get().expected.items) |r| {
        if (eq(r.runner, runner) and eq(r.source, source)) out.append(a, r.file) catch @panic("oom");
    }
    return out.items;
}

fn inCommaList(list: []const u8, op: []const u8) bool {
    var it = std.mem.splitScalar(u8, list, ',');
    while (it.next()) |x| {
        if (eq(x, op)) return true;
    }
    return false;
}

/// The reason tag of the per-line skip that drops `case`, or null. Native has
/// no skips; a source without a .skip file has none either.
pub fn skipTag(case: *const Case) ?[]const u8 {
    const src: []const u8 = switch (case.source) {
        .Dectest => "dectest",
        .Fptest => "fptest",
        .Intel => "intel",
        .Cairo => "cairo",
        .Native => return null,
    };
    const sk = &get().skips[sourceIndex(src).?];
    const text = std.mem.trim(u8, case.text, " \t\r\n");
    if (sk.attrs.items.len > 0) {
        var toks: [32][]const u8 = undefined;
        var nt: usize = 0;
        var it = std.mem.tokenizeAny(u8, text, " \t");
        while (it.next()) |t| : (nt += 1) {
            if (nt >= toks.len) break;
            toks[nt] = t;
        }
        for (sk.attrs.items) |at| {
            if (nt == 0 or !inCommaList(at.ops, toks[0])) continue;
            for (toks[0..nt]) |t| {
                if (eq(t, at.attribute)) return at.tag;
            }
        }
    }
    return sk.lines.get(text);
}

/// The distinct dispatch tokens the shared maps' include values name.
pub fn includedTokens(a: std.mem.Allocator) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (0..MAPPED_SOURCES.len) |i| {
        var it = get().maps[i].include.valueIterator();
        while (it.next()) |canonical| {
            const t = tokenForCanonical(canonical.*) orelse continue;
            var seen = false;
            for (out.items) |x| {
                if (eq(x, t)) seen = true;
            }
            if (!seen) out.append(a, t) catch @panic("oom");
        }
    }
    return out.items;
}

// MARK: - Load

const MAX_FILE: usize = 32 * 1024 * 1024;

fn addError(d: *Data, a: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    d.errors.append(a, std.fmt.allocPrint(a, fmt, args) catch "oom") catch {};
}

fn readData(a: std.mem.Allocator, io: std.Io, name: []const u8, d: *Data, optional: bool) ?[]const u8 {
    const path = std.fmt.allocPrint(a, "{s}/{s}", .{ CORPUS_DIR, name }) catch @panic("oom");
    return std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(MAX_FILE)) catch |e| {
        if (!optional) addError(d, a, "{s}: {s}", .{ path, @errorName(e) });
        return null;
    };
}

/// Split on tabs into exactly `count` fields (the last keeps any further tabs),
/// or null when there are fewer or one is blank.
fn fields(line: []const u8, comptime count: usize) ?[count][]const u8 {
    var out: [count][]const u8 = undefined;
    var rest = line;
    var i: usize = 0;
    while (i < count - 1) : (i += 1) {
        const tab = std.mem.indexOfScalar(u8, rest, '\t') orelse return null;
        out[i] = std.mem.trim(u8, rest[0..tab], " \r");
        rest = rest[tab + 1 ..];
    }
    out[count - 1] = std.mem.trim(u8, rest, " \r");
    for (out) |f| {
        if (f.len == 0) return null;
    }
    return out;
}

const LineIter = struct {
    it: std.mem.SplitIterator(u8, .scalar),
    number: usize = 0,

    fn next(self: *LineIter) ?[]const u8 {
        while (self.it.next()) |line| {
            self.number += 1;
            const t = std.mem.trim(u8, line, " \t\r");
            if (t.len == 0 or t[0] == '#') continue;
            return line;
        }
        return null;
    }
};

fn lines(text: []const u8) LineIter {
    return .{ .it = std.mem.splitScalar(u8, text, '\n') };
}

fn load() Data {
    const a = std.heap.page_allocator;
    var threaded: std.Io.Threaded = .init(a, .{});
    const io = threaded.io();
    var d = Data{};

    if (readData(a, io, "files.index", &d, false)) |text| {
        var it = lines(text);
        while (it.next()) |line| {
            const f = fields(line, 2) orelse {
                addError(&d, a, "files.index:{d}: expected <source>\\t<file>", .{it.number});
                continue;
            };
            const i = sourceIndex(f[0]) orelse {
                addError(&d, a, "files.index:{d}: unknown source {s}", .{ it.number, f[0] });
                continue;
            };
            d.files[i].append(a, f[1]) catch @panic("oom");
        }
    }

    for (MAPPED_SOURCES, 0..) |src, si| {
        const mapName = std.fmt.allocPrint(a, "{s}.map", .{src}) catch @panic("oom");
        if (readData(a, io, mapName, &d, false)) |text| {
            var it = lines(text);
            while (it.next()) |line| {
                const f = fields(line, 3) orelse {
                    addError(&d, a, "{s}.map:{d}: expected 3 tab-separated fields", .{ src, it.number });
                    continue;
                };
                const m = &d.maps[si];
                if (eq(f[0], "scope")) {
                    m.scope.put(a, f[1], f[2]) catch @panic("oom");
                } else if (eq(f[0], "include")) {
                    if (tokenForCanonical(f[2]) == null) {
                        addError(&d, a, "{s}.map:{d}: {s} includes {s}, which has no entry in CANONICAL", .{ src, it.number, f[1], f[2] });
                    } else {
                        m.include.put(a, f[1], f[2]) catch @panic("oom");
                    }
                } else if (eq(f[0], "exclude")) {
                    m.exclude.put(a, f[1], f[2]) catch @panic("oom");
                } else {
                    addError(&d, a, "{s}.map:{d}: unknown entry kind '{s}'", .{ src, it.number, f[0] });
                }
            }
        }
        const skipName = std.fmt.allocPrint(a, "{s}.skip", .{src}) catch @panic("oom");
        if (readData(a, io, skipName, &d, true)) |text| { // fptest has no skip file
            var it = lines(text);
            while (it.next()) |line| {
                const sk = &d.skips[si];
                if (line[0] == '=') continue; // a reason definition; the tag is what we report
                if (std.mem.startsWith(u8, line, "line\t")) {
                    const f = fields(line, 3) orelse {
                        addError(&d, a, "{s}.skip:{d}: expected line\\t<tag>\\t<line>", .{ src, it.number });
                        continue;
                    };
                    sk.lines.put(a, f[2], f[1]) catch @panic("oom");
                } else if (std.mem.startsWith(u8, line, "attr\t")) {
                    const f = fields(line, 4) orelse {
                        addError(&d, a, "{s}.skip:{d}: expected attr\\t<tag>\\t<ops>\\t<attribute>", .{ src, it.number });
                        continue;
                    };
                    sk.attrs.append(a, .{ .tag = f[1], .ops = f[2], .attribute = f[3] }) catch @panic("oom");
                } else {
                    addError(&d, a, "{s}.skip:{d}: unknown entry", .{ src, it.number });
                }
            }
        }
    }

    if (readData(a, io, "runner.exclude", &d, false)) |text| {
        var it = lines(text);
        while (it.next()) |line| {
            const f = fields(line, 4) orelse {
                addError(&d, a, "runner.exclude:{d}: expected 4 tab-separated fields", .{it.number});
                continue;
            };
            const colon = std.mem.indexOfScalar(u8, f[0], ':');
            d.runner_exclusions.append(a, .{
                .port = if (colon) |c| f[0][0..c] else f[0],
                .runner = if (colon) |c| f[0][c + 1 ..] else "",
                .source = f[1],
                .token = f[2],
            }) catch @panic("oom");
        }
    }

    if (readData(a, io, "expected.tsv", &d, false)) |text| {
        var it = lines(text);
        while (it.next()) |line| {
            const f = fields(line, 6) orelse {
                addError(&d, a, "expected.tsv:{d}: expected 6 tab-separated fields", .{it.number});
                continue;
            };
            if (!eq(f[0], PORT)) continue;
            const cases = std.fmt.parseInt(u64, f[4], 10) catch {
                addError(&d, a, "expected.tsv:{d}: counts are not integers", .{it.number});
                continue;
            };
            const skipped = std.fmt.parseInt(u64, f[5], 10) catch {
                addError(&d, a, "expected.tsv:{d}: counts are not integers", .{it.number});
                continue;
            };
            d.expected.append(a, .{ .runner = f[1], .source = f[2], .file = f[3], .want = .{ .cases = cases, .skipped = skipped } }) catch @panic("oom");
        }
        if (d.expected.items.len == 0) addError(&d, a, "expected.tsv: no rows for port {s}", .{PORT});
    }
    return d;
}

/// The cairo tests run only when ROSETTA_CAIRO=1 (CairoVectorsWorkOrder.md D-3
/// (b)); otherwise they return error.SkipZigTest, reported skipped, never passed.
pub fn cairoEnabled() bool {
    const v = std.testing.environ.getAlloc(std.heap.page_allocator, "ROSETTA_CAIRO") catch return false;
    defer std.heap.page_allocator.free(v);
    return std.mem.eql(u8, v, "1");
}
