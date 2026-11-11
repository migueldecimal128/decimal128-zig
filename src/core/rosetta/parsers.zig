//! The four corpus parsers (dectest / fptest / intel / native), ported from the
//! Rust value-return-arm harness. Each appends in-scope `Case`s to a list, all
//! strings allocated into the caller's arena.

const std = @import("std");
const Round = @import("../round.zig").Round;
const cse = @import("case.zig");
const Case = cse.Case;
const Source = cse.Source;

const List = std.ArrayList(Case);

fn dupe(a: std.mem.Allocator, s: []const u8) []const u8 {
    return a.dupe(u8, s) catch @panic("oom");
}
fn lower(a: std.mem.Allocator, s: []const u8) []const u8 {
    const d = a.alloc(u8, s.len) catch @panic("oom");
    for (s, 0..) |c, i| d[i] = std.ascii.toLower(c);
    return d;
}
inline fn isWs(c: u8) bool {
    return (c == ' ') or (c == '\t') or (c == '\r') or (c == '\n');
}
fn eqIgnoreCaseLetters(a: []const u8, comptime b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

// MARK: - dectest

const Env = struct { precision: i64, rounding: ?Round };

fn roundingFromName(name: []const u8) ?Round {
    if (std.mem.eql(u8, name, "half_even")) return Round.ROUND_TIES_TO_EVEN;
    if (std.mem.eql(u8, name, "half_up")) return Round.ROUND_TIES_TO_AWAY;
    if (std.mem.eql(u8, name, "ceiling")) return Round.ROUND_TOWARD_POSITIVE;
    if (std.mem.eql(u8, name, "floor")) return Round.ROUND_TOWARD_NEGATIVE;
    if (std.mem.eql(u8, name, "down")) return Round.ROUND_TOWARD_ZERO;
    return null; // up / 05up / half_down / unknown
}

fn conditionLetter(c: []const u8) ?u8 {
    if (eqIgnoreCaseLetters(c, "invalid_operation") or eqIgnoreCaseLetters(c, "division_undefined") or
        eqIgnoreCaseLetters(c, "division_impossible") or eqIgnoreCaseLetters(c, "conversion_syntax")) return 'i';
    if (eqIgnoreCaseLetters(c, "division_by_zero")) return 'z';
    if (eqIgnoreCaseLetters(c, "overflow")) return 'o';
    if (eqIgnoreCaseLetters(c, "underflow")) return 'u';
    if (eqIgnoreCaseLetters(c, "inexact")) return 'x';
    return null;
}

fn expectedFlags(a: std.mem.Allocator, rhs: []const u8) []const u8 {
    var x = false;
    var u = false;
    var o = false;
    var z = false;
    var i = false;
    var it = std.mem.tokenizeAny(u8, rhs, " \t\r\n");
    while (it.next()) |tok| {
        switch (conditionLetter(tok) orelse 0) {
            'x' => x = true,
            'u' => u = true,
            'o' => o = true,
            'z' => z = true,
            'i' => i = true,
            else => {},
        }
    }
    var buf: [5]u8 = undefined;
    var n: usize = 0;
    if (x) {
        buf[n] = 'x';
        n += 1;
    }
    if (u) {
        buf[n] = 'u';
        n += 1;
    }
    if (o) {
        buf[n] = 'o';
        n += 1;
    }
    if (z) {
        buf[n] = 'z';
        n += 1;
    }
    if (i) {
        buf[n] = 'i';
        n += 1;
    }
    return dupe(a, buf[0..n]);
}

fn stripComment(line: []const u8) []const u8 {
    if (std.mem.indexOf(u8, line, "--")) |idx| return line[0..idx];
    return line;
}
fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

// Split on whitespace into at most `limit` tokens; the final token keeps trailing
// text verbatim (trimmed). Writes into `out` (len >= limit), returns count.
fn splitWhitespaceLimit(s: []const u8, limit: usize, out: [][]const u8) usize {
    const n = s.len;
    var i: usize = 0;
    var count: usize = 0;
    while (i < n and count < limit - 1) {
        while (i < n and isWs(s[i])) i += 1;
        if (i >= n) break;
        const start = i;
        while (i < n and !isWs(s[i])) i += 1;
        out[count] = s[start..i];
        count += 1;
    }
    while (i < n and isWs(s[i])) i += 1;
    if (i < n) {
        out[count] = trim(s[i..n]);
        count += 1;
    }
    return count;
}

// Parse a possibly-quoted token starting at `start`; returns (token, next-index).
// Doubled quote inside a quoted token is a literal quote (allocates then).
const Tok = struct { token: []const u8, next: usize };
fn parseQuotedToken(a: std.mem.Allocator, chars: []const u8, start: usize) Tok {
    const n = chars.len;
    const first = chars[start];
    if (first != '\'' and first != '"') {
        var i = start;
        while (i < n and !isWs(chars[i])) i += 1;
        return .{ .token = chars[start..i], .next = i };
    }
    const quote = first;
    var sb = std.ArrayList(u8).empty;
    var i = start + 1;
    while (i < n) {
        const c = chars[i];
        if (c == quote) {
            if (i + 1 < n and chars[i + 1] == quote) {
                sb.append(a, quote) catch @panic("oom");
                i += 2;
                continue;
            }
            return .{ .token = sb.toOwnedSlice(a) catch @panic("oom"), .next = i + 1 };
        }
        sb.append(a, c) catch @panic("oom");
        i += 1;
    }
    @panic("unterminated quoted token");
}

fn extractOperands(a: std.mem.Allocator, text: []const u8, max: usize, out: [][]const u8) usize {
    const n = text.len;
    var i: usize = 0;
    var count: usize = 0;
    while (i < n and count < max) {
        while (i < n and isWs(text[i])) i += 1;
        if (i >= n) break;
        const t = parseQuotedToken(a, text, i);
        out[count] = t.token;
        count += 1;
        i = t.next;
    }
    return count;
}

pub fn parseDectest(a: std.mem.Allocator, input: []const u8, list: *List) void {
    var env = Env{ .precision = 34, .rounding = Round.ROUND_TIES_TO_EVEN };
    var lines = std.mem.splitScalar(u8, input, '\n');
    while (lines.next()) |line| {
        const raw = trim(stripComment(line));
        if (raw.len == 0) continue;

        const has_colon = std.mem.indexOfScalar(u8, raw, ':') != null;
        const has_arrow = std.mem.indexOf(u8, raw, "->") != null;
        if (has_colon and !has_arrow) {
            applyDirective(&env, raw);
            continue;
        }
        const rounding = env.rounding orelse continue;
        if (env.precision != 34) continue;
        if (!has_arrow) continue;
        parseCase(a, raw, rounding, list);
    }
}

fn applyDirective(env: *Env, line: []const u8) void {
    const colon = std.mem.indexOfScalar(u8, line, ':') orelse return;
    var keyBuf: [64]u8 = undefined;
    var valBuf: [64]u8 = undefined;
    const keyRaw = trim(line[0..colon]);
    const valRaw = trim(line[colon + 1 ..]);
    if (keyRaw.len >= keyBuf.len or valRaw.len >= valBuf.len) return;
    const key = std.ascii.lowerString(keyBuf[0..keyRaw.len], keyRaw);
    const value = std.ascii.lowerString(valBuf[0..valRaw.len], valRaw);
    if (std.mem.eql(u8, key, "precision")) {
        env.precision = std.fmt.parseInt(i64, value, 10) catch env.precision;
    } else if (std.mem.eql(u8, key, "rounding")) {
        env.rounding = roundingFromName(value);
    }
}

fn parseCase(a: std.mem.Allocator, line: []const u8, rounding: Round, list: *List) void {
    const arrow = std.mem.indexOf(u8, line, "->") orelse return;
    const lhs = line[0..arrow];
    const rhs = line[arrow + 2 ..];

    var lhsTok: [3][]const u8 = undefined;
    const nLhs = splitWhitespaceLimit(lhs, 3, &lhsTok);
    if (nLhs < 3) return;
    const operation = lower(a, lhsTok[1]);
    var opsBuf: [3][]const u8 = undefined;
    const nOps = extractOperands(a, lhsTok[2], 3, &opsBuf);
    if (nOps == 0) return;

    const rhsTrim = trim(rhs);
    var resBuf: [1][]const u8 = undefined;
    if (extractOperands(a, rhsTrim, 1, &resBuf) == 0) return;

    // Drop encoding-placeholder cases (bare `#` operand).
    for (opsBuf[0..nOps]) |o| {
        if (std.mem.eql(u8, o, "#")) return;
    }
    const operands = a.dupe([]const u8, opsBuf[0..nOps]) catch @panic("oom");
    list.append(a, .{
        .source = .Dectest,
        .text = dupe(a, line),
        .operation = operation,
        .operands = operands,
        .result = resBuf[0],
        .expected_flags = expectedFlags(a, rhsTrim),
        .rounding = rounding,
        .traps = "",
    }) catch @panic("oom");
}

// MARK: - fptest

pub const FPTEST_FILES = [_][]const u8{
    "Decimal-Basic-Types-Inputs.fptest",
    "Decimal-Basic-Types-Intermediate.fptest",
    "Decimal-Clamping.fptest",
    "Decimal-Mul-Trailing-Zeros.fptest",
    "Decimal-Overflow-correctedByMTH.fptest",
    "Decimal-Rounding.fptest",
    "Decimal-Trailing-And-Leading-Zeros-Input.fptest",
    "Decimal-Trailing-And-Leading-Zeros-Result.fptest",
    "Decimal-Underflow.fptest",
};

fn fpOperation(symbol: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, symbol, "+")) return "add";
    if (std.mem.eql(u8, symbol, "-")) return "subtract";
    if (std.mem.eql(u8, symbol, "*")) return "multiply";
    if (std.mem.eql(u8, symbol, "/")) return "divide";
    return null;
}
fn fpRounding(r: []const u8) Round {
    if (std.mem.eql(u8, r, "=0")) return Round.ROUND_TIES_TO_EVEN;
    if (std.mem.eql(u8, r, "=^")) return Round.ROUND_TIES_TO_AWAY;
    if (std.mem.eql(u8, r, ">")) return Round.ROUND_TOWARD_POSITIVE;
    if (std.mem.eql(u8, r, "<")) return Round.ROUND_TOWARD_NEGATIVE;
    if (std.mem.eql(u8, r, "0")) return Round.ROUND_TOWARD_ZERO;
    @panic("unknown fptest rounding");
}
fn isTrappedException(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (std.mem.indexOfScalar(u8, "xuozi", c) == null) return false;
    }
    return true;
}

pub fn parseFptest(a: std.mem.Allocator, input: []const u8, list: *List) void {
    var lines = std.mem.splitScalar(u8, input, '\n');
    while (lines.next()) |line| {
        var toks: [32][]const u8 = undefined;
        var nt: usize = 0;
        var it = std.mem.tokenizeAny(u8, line, " \t\r\n");
        while (it.next()) |t| : (nt += 1) {
            if (nt >= toks.len) break;
            toks[nt] = t;
        }
        if (nt == 0) continue;
        const head = toks[0];
        if (!std.mem.startsWith(u8, head, "d128")) continue;
        const symbol = head[4..];
        const operation = fpOperation(symbol) orelse continue;
        const round = toks[1];

        var i: usize = 2;
        var traps: []const u8 = "";
        if (isTrappedException(toks[2])) {
            traps = toks[2];
            i += 1;
        }
        var opsBuf: [4][]const u8 = undefined;
        var nOps: usize = 0;
        while (i < nt and !std.mem.eql(u8, toks[i], "->")) : (i += 1) {
            opsBuf[nOps] = toks[i];
            nOps += 1;
        }
        i += 1; // skip "->"
        if (i >= nt) continue;
        const result = toks[i];
        i += 1;
        const exceptions = if (i < nt) toks[i] else "";

        const operands = a.dupe([]const u8, opsBuf[0..nOps]) catch @panic("oom");
        list.append(a, .{
            .source = .Fptest,
            .text = dupe(a, trim(line)),
            .operation = operation,
            .operands = operands,
            .result = dupe(a, result),
            .expected_flags = cse.flag_letters_canonical(a, exceptions),
            .rounding = fpRounding(round),
            .traps = dupe(a, traps),
        }) catch @panic("oom");
    }
}

// MARK: - intel

pub const INTEL_FILE = "readtest.in";

fn intelOperation(func: []const u8) ?[]const u8 {
    const map = .{
        .{ "bid128_abs", "abs" },                                                 .{ "bid128_add", "add" },
        .{ "bid128_class", "ieeeclass" },                                         .{ "bid128_copySign", "copysign" },
        .{ "bid128_div", "divide" },                                              .{ "bid128_exp", "exp" },
        .{ "bid128_exp10", "exp10" },                                             .{ "bid128_fma", "fma" },
        .{ "bid128_isFinite", "isfinite" },                                       .{ "bid128_isInf", "isinf" },
        .{ "bid128_isNaN", "isnan" },                                             .{ "bid128_isNormal", "isnormal" },
        .{ "bid128_isSignaling", "issignaling" },                                 .{ "bid128_isSigned", "issigned" },
        .{ "bid128_isSubnormal", "issubnormal" },                                 .{ "bid128_isZero", "iszero" },
        .{ "bid128_log", "ln" },                                                  .{ "bid128_log10", "log10" },
        .{ "bid128_log1p", "lnp1" },                                              .{ "bid128_expm1", "expm1" },
        .{ "bid128_maxnum", "max" },                                              .{ "bid128_maxnum_mag", "maxmag" },
        .{ "bid128_minnum", "min" },                                              .{ "bid128_minnum_mag", "minmag" },
        .{ "bid128_mul", "multiply" },                                            .{ "bid128_nextdown", "nextminus" },
        .{ "bid128_nextup", "nextplus" },                                         .{ "bid128_quantexp", "quantexp" },
        .{ "bid128_quantize", "quantize" },                                       .{ "bid128_quiet_equal", "isequal" },
        .{ "bid128_quiet_greater", "isgreater" },                                 .{ "bid128_quiet_greater_equal", "isgreaterequal" },
        .{ "bid128_quiet_greater_unordered", "isgreaterunordered" },              .{ "bid128_quiet_less", "isless" },
        .{ "bid128_quiet_less_equal", "islessequal" },                            .{ "bid128_quiet_less_unordered", "islessunordered" },
        .{ "bid128_quiet_not_equal", "isnotequal" },                              .{ "bid128_quiet_not_greater", "isnotgreater" },
        .{ "bid128_quiet_not_less", "isnotless" },                                .{ "bid128_quiet_ordered", "isordered" },
        .{ "bid128_quiet_unordered", "isunordered" },                             .{ "bid128_rem", "remaindernear" },
        .{ "bid128_round_integral_exact", "tointegralx" },                        .{ "bid128_round_integral_nearest_away", "round_integral_nearest_away" },
        .{ "bid128_round_integral_nearest_even", "round_integral_nearest_even" }, .{ "bid128_round_integral_negative", "round_integral_negative" },
        .{ "bid128_round_integral_positive", "round_integral_positive" },         .{ "bid128_round_integral_zero", "round_integral_zero" },
        .{ "bid128_sameQuantum", "samequantum" },                                 .{ "bid128_scalbn", "scaleb" },
        .{ "bid128_signaling_greater", "sig_greater" },                           .{ "bid128_signaling_greater_equal", "sig_greater_equal" },
        .{ "bid128_signaling_greater_unordered", "sig_greater_unordered" },       .{ "bid128_signaling_less", "sig_less" },
        .{ "bid128_signaling_less_equal", "sig_less_equal" },                     .{ "bid128_signaling_less_unordered", "sig_less_unordered" },
        .{ "bid128_signaling_not_greater", "sig_not_greater" },                   .{ "bid128_signaling_not_less", "sig_not_less" },
        .{ "bid128_sqrt", "sqrt" },                                               .{ "bid128_sub", "subtract" },
        .{ "bid128_to_int64_ceil", "to_int64_ceil" },                             .{ "bid128_to_int64_floor", "to_int64_floor" },
        .{ "bid128_to_int64_int", "to_int64_int" },                               .{ "bid128_to_int64_rnint", "to_int64_rnint" },
        .{ "bid128_to_int64_rninta", "to_int64_rninta" },                         .{ "bid128_to_int64_xceil", "to_int64_xceil" },
        .{ "bid128_to_int64_xfloor", "to_int64_xfloor" },                         .{ "bid128_to_int64_xint", "to_int64_xint" },
        .{ "bid128_to_int64_xrnint", "to_int64_xrnint" },                         .{ "bid128_to_int64_xrninta", "to_int64_xrninta" },
        // Unsigned convert-to-integer: full directed family (five directions ×
        // {quiet, signal-inexact}), mirroring the signed to_int64 set.
        .{ "bid128_to_uint64_ceil", "to_uint64_ceil" },                           .{ "bid128_to_uint64_floor", "to_uint64_floor" },
        .{ "bid128_to_uint64_int", "to_uint64_int" },                             .{ "bid128_to_uint64_rnint", "to_uint64_rnint" },
        .{ "bid128_to_uint64_rninta", "to_uint64_rninta" },                       .{ "bid128_to_uint64_xceil", "to_uint64_xceil" },
        .{ "bid128_to_uint64_xfloor", "to_uint64_xfloor" },                       .{ "bid128_to_uint64_xint", "to_uint64_xint" },
        .{ "bid128_to_uint64_xrnint", "to_uint64_xrnint" },                       .{ "bid128_to_uint64_xrninta", "to_uint64_xrninta" },
        .{ "bid128_totalOrder", "totalorder" },                                   .{ "bid128_totalOrderMag", "totalordermag" },
    };
    inline for (map) |pair| {
        if (std.mem.eql(u8, func, pair[0])) return pair[1];
    }
    return null;
}

fn intelRounding(code: i64) Round {
    return switch (code) {
        0 => Round.ROUND_TIES_TO_EVEN,
        1 => Round.ROUND_TOWARD_NEGATIVE,
        2 => Round.ROUND_TOWARD_POSITIVE,
        3 => Round.ROUND_TOWARD_ZERO,
        4 => Round.ROUND_TIES_TO_AWAY,
        else => @panic("bad Intel rounding code"),
    };
}

fn intelFlagLetters(a: std.mem.Allocator, reg: i64) []const u8 {
    var buf: [5]u8 = undefined;
    var n: usize = 0;
    if (reg & 0x20 != 0) {
        buf[n] = 'x';
        n += 1;
    }
    if (reg & 0x10 != 0) {
        buf[n] = 'u';
        n += 1;
    }
    if (reg & 0x08 != 0) {
        buf[n] = 'o';
        n += 1;
    }
    if (reg & 0x04 != 0) {
        buf[n] = 'z';
        n += 1;
    }
    if (reg & 0x01 != 0) {
        buf[n] = 'i';
        n += 1;
    }
    return dupe(a, buf[0..n]);
}

fn stripHexPrefix(tok: []const u8) []const u8 {
    if (std.mem.startsWith(u8, tok, "0x") or std.mem.startsWith(u8, tok, "0X")) return tok[2..];
    return tok;
}
fn isFlagRegister(tok: []const u8) bool {
    const t = stripHexPrefix(tok);
    if (t.len < 1 or t.len > 2) return false;
    for (t) |b| {
        if (!std.ascii.isHex(b)) return false;
    }
    return true;
}

pub fn parseIntel(a: std.mem.Allocator, input: []const u8, list: *List) void {
    var lines = std.mem.splitScalar(u8, input, '\n');
    while (lines.next()) |line| {
        const body = if (std.mem.indexOf(u8, line, "--")) |idx| line[0..idx] else line;
        var toks: [16][]const u8 = undefined;
        var nt: usize = 0;
        var it = std.mem.tokenizeAny(u8, body, " \t\r\n");
        while (it.next()) |t| : (nt += 1) {
            if (nt >= toks.len) break;
            toks[nt] = t;
        }
        if (nt == 0) continue;
        const operation = intelOperation(toks[0]) orelse continue;

        var flagIdx: ?usize = null;
        var j = nt;
        while (j > 0) {
            j -= 1;
            if (isFlagRegister(toks[j])) {
                flagIdx = j;
                break;
            }
        }
        const fi = flagIdx orelse continue;
        if (fi < 4) continue;
        const rcode = std.fmt.parseInt(i64, toks[1], 10) catch continue;
        const rounding = intelRounding(rcode);
        const flagReg = std.fmt.parseInt(i64, stripHexPrefix(toks[fi]), 16) catch continue;
        const result = toks[fi - 1];
        const operands = a.dupe([]const u8, toks[2 .. fi - 1]) catch @panic("oom");

        list.append(a, .{
            .source = .Intel,
            .text = dupe(a, trim(line)),
            .operation = operation,
            .operands = operands,
            .result = dupe(a, result),
            .expected_flags = intelFlagLetters(a, flagReg),
            .rounding = rounding,
            .traps = "",
        }) catch @panic("oom");
    }
}

// MARK: - native

fn nativeOperation(name: []const u8) ?[]const u8 {
    const map = .{
        .{ "d128_add_ctx", "add" },                                             .{ "d128_subtract_ctx", "subtract" },
        .{ "d128_multiply_ctx", "multiply" },                                   .{ "d128_divide_ctx", "divide" },
        .{ "d128_fma_ctx", "fma" },                                             .{ "d128_sqrt_ctx", "sqrt" },
        .{ "d128_compare_ctx", "compare" },                                     .{ "d128_compareSignaling_ctx", "comparesig" },
        .{ "d128_pow_ctx", "pow" },                                             .{ "d128_pown_ctx", "pown" },
        .{ "d128_rootn_ctx", "rootn" },                                         .{ "d128_compound_ctx", "compound" },
        .{ "d128_exp_ctx", "exp" },                                             .{ "d128_exp10_ctx", "exp10" },
        .{ "d128_ln_ctx", "ln" },                                               .{ "d128_log10_ctx", "log10" },
        .{ "d128_lnp1_ctx", "lnp1" },                                           .{ "d128_log2p1_ctx", "log2p1" },
        .{ "d128_log10p1_ctx", "log10p1" },                                     .{ "d128_expm1_ctx", "expm1" },
        .{ "d128_exp10m1_ctx", "exp10m1" },                                     .{ "d128_toString", "tosci" },
        .{ "d128_toEngString", "toeng" },                                       .{ "d128_toExpString", "toexp" },
        .{ "d128_toRawString", "toraw" },                                       .{ "d128_isLess_ctx", "isless" },
        .{ "d128_isEqual_ctx", "isequal" },                                     .{ "d128_isFinite", "isfinite" },
        .{ "d128_isInf", "isinf" },                                             .{ "d128_isNaN", "isnan" },
        .{ "d128_isQNaN", "isqnan" },                                           .{ "d128_isSignaling", "issignaling" },
        .{ "d128_isSigned", "issigned" },                                       .{ "d128_roundToIntegralSignalInexact", "tointegralx" },
        .{ "d128_round_integral_nearest_even", "round_integral_nearest_even" }, .{ "d128_round_integral_nearest_away", "round_integral_nearest_away" },
        .{ "d128_round_integral_zero", "round_integral_zero" },                 .{ "d128_round_integral_positive", "round_integral_positive" },
        .{ "d128_round_integral_negative", "round_integral_negative" },         .{ "d128_minimum_ctx", "minimum" },
        .{ "d128_maximum_ctx", "maximum" },                                     .{ "d128_minimumMagnitude_ctx", "minimummag" },
        .{ "d128_maximumMagnitude_ctx", "maximummag" },                         .{ "d128_minimumNumber_ctx", "min" },
        .{ "d128_maximumNumber_ctx", "max" },                                   .{ "d128_minimumMagnitudeNumber_ctx", "minmag" },
        .{ "d128_maximumMagnitudeNumber_ctx", "maxmag" },                       .{ "d128_totalOrder", "totalorder" },
        .{ "d128_totalOrderMag", "totalordermag" },                             .{ "d128_fitsInt64", "fitsint64" },
        .{ "d128_fitsUInt64", "fitsuint64" },                                   .{ "d128_square_ctx", "square" },
        .{ "d128_from_bid64", "from_bid64" },                                   .{ "d128_from_dpd64", "from_dpd64" },
        .{ "d128_parse", "parse" },
    };
    inline for (map) |pair| {
        if (std.mem.eql(u8, name, pair[0])) return pair[1];
    }
    return null;
}

fn nativeRounding(name: []const u8) Round {
    if (std.mem.eql(u8, name, "TIES_TO_EVEN")) return Round.ROUND_TIES_TO_EVEN;
    if (std.mem.eql(u8, name, "TIES_TO_AWAY")) return Round.ROUND_TIES_TO_AWAY;
    if (std.mem.eql(u8, name, "TOWARD_ZERO")) return Round.ROUND_TOWARD_ZERO;
    if (std.mem.eql(u8, name, "TOWARD_POSITIVE")) return Round.ROUND_TOWARD_POSITIVE;
    if (std.mem.eql(u8, name, "TOWARD_NEGATIVE")) return Round.ROUND_TOWARD_NEGATIVE;
    @panic("native: unknown rounding name");
}

/// Every line that is not blank or a `//` comment must be a case: a line without
/// `->`, with too few or too many tokens, or with an unknown op name panics with
/// `file:line` (a loud authoring error, Swift's rule) instead of being dropped.
/// So a file's case count is its active line count (D48ZigWorkOrder.md Z-10).
pub fn parseNative(a: std.mem.Allocator, input: []const u8, file: []const u8, list: *List) void {
    var lines = std.mem.splitScalar(u8, input, '\n');
    var lineNo: usize = 0;
    while (lines.next()) |line| {
        lineNo += 1;
        const trimmed = trim(line);
        if (trimmed.len == 0 or std.mem.startsWith(u8, trimmed, "//")) continue;
        var toks: [16][]const u8 = undefined;
        var nt: usize = 0;
        var it = std.mem.tokenizeAny(u8, trimmed, " \t\r\n");
        while (it.next()) |t| : (nt += 1) {
            if (nt >= toks.len) std.debug.panic("native {s}:{d}: more than {d} tokens: {s}", .{ file, lineNo, toks.len, trimmed });
            toks[nt] = t;
        }
        var arrow: ?usize = null;
        for (toks[0..nt], 0..) |t, idx| {
            if (std.mem.eql(u8, t, "->")) {
                arrow = idx;
                break;
            }
        }
        const ai = arrow orelse std.debug.panic("native {s}:{d}: no '->': {s}", .{ file, lineNo, trimmed });
        if (ai < 3 or ai + 1 >= nt) std.debug.panic("native {s}:{d}: too few tokens: {s}", .{ file, lineNo, trimmed });
        const operation = nativeOperation(toks[0]) orelse std.debug.panic("native {s}:{d}: unknown op {s}", .{ file, lineNo, toks[0] });
        const rounding = nativeRounding(toks[1]);
        const operands = a.dupe([]const u8, toks[2..ai]) catch @panic("oom");
        const result = toks[ai + 1];
        const flags = if (ai + 2 < nt) toks[ai + 2] else "";

        list.append(a, .{
            .source = .Native,
            .text = dupe(a, trimmed),
            .operation = operation,
            .operands = operands,
            .result = dupe(a, result),
            .expected_flags = cse.flag_letters_canonical(a, flags),
            .rounding = rounding,
            .traps = "",
        }) catch @panic("oom");
    }
}
