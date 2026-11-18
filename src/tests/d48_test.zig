// The D48 domain (D48ZigWorkOrder.md Phase 2): every D48 operation against the
// Python decimal prec=48 oracle in resources/d48/ops.txt (22,505 vectors, from
// decimal128-workorder/d48-prototype/gen_d48_vectors.py), bit for bit — sign,
// qExp and coefficient; a zero result only has to be zero (the domain has no −0
// and no zero cohort). Plus the prototype's unit tests.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const d48m = @import("../core/d48.zig");
const D48 = d48m.D48;
const d48_parse = @import("../core/d128_parse.zig").d48_parse;
const addsub = @import("../core/d48_addsub.zig");
const div = @import("../core/d48_div.zig");
const fma = @import("../core/d48_fma.zig");
const sqrtm = @import("../core/d48_sqrt.zig");
const rti = @import("../core/d48_round_to_integral.zig");
const d48_cmpMag = @import("../core/d48_compare.zig").d48_cmpMag;
const d48_finalize_320 = @import("../core/d48_finalize.zig").d48_finalize_320;
const r = @import("../primitive/residue.zig");
const U320 = @import("../primitive/u320.zig").U320;

fn d48(text: []const u8) D48 {
    return d48_parse(text);
}

fn sameD48(got: D48, want: D48) bool {
    if (d48m.d48_isZero(want)) return d48m.d48_isZero(got);
    return (got.qExpAndSignBit == want.qExpAndSignBit) and (d48m.d48_u160(got).v == d48m.d48_u160(want).v);
}

/// `[-]coefficientE<qExp>`.
fn show(buf: []u8, v: D48) []const u8 {
    return std.fmt.bufPrint(buf, "{s}{d}E{d}", .{ if (d48m.d48_signFlag(v)) "-" else "", d48m.d48_u320(v).v, d48m.d48_qExp(v) }) catch unreachable;
}

fn expectShow(want: []const u8, v: D48) !void {
    var buf: [128]u8 = undefined;
    try t.expectEqualStrings(want, show(&buf, v));
}

/// Run `op args -> expected` lines; returns (total, failures), printing the
/// first failures when `report` is set.
fn runVectors(lines: []const []const u8, report: bool) ![2]usize {
    var total: usize = 0;
    var failures: usize = 0;
    for (lines) |line| {
        if ((line.len == 0) or (line[0] == '#')) continue;
        var it = std.mem.tokenizeScalar(u8, line, ' ');
        const op = it.next().?;
        var args: [3]D48 = undefined;
        var nargs: usize = 0;
        var expected: []const u8 = undefined;
        while (it.next()) |tok| {
            if (std.mem.eql(u8, tok, "->")) {
                expected = it.next().?;
                break;
            }
            args[nargs] = d48(tok);
            nargs += 1;
        }
        total += 1;
        var ok = true;
        if (std.mem.eql(u8, op, "cmp")) {
            ok = d48_cmpMag(args[0], args[1]) == try std.fmt.parseInt(i64, expected, 10);
        } else if (std.mem.eql(u8, op, "tol")) {
            const want: i64 = if (std.mem.eql(u8, expected, "MIN")) std.math.minInt(i64) else try std.fmt.parseInt(i64, expected, 10);
            ok = rti.d48_toLongOrMin(args[0]) == want;
        } else {
            const got: D48 = if (std.mem.eql(u8, op, "add"))
                addsub.d48_add(args[0], args[1])
            else if (std.mem.eql(u8, op, "sub"))
                addsub.d48_subtract(args[0], args[1])
            else if (std.mem.eql(u8, op, "mul"))
                d48m.d48_multiply(args[0], args[1])
            else if (std.mem.eql(u8, op, "sqr"))
                d48m.d48_square(args[0])
            else if (std.mem.eql(u8, op, "div"))
                div.d48_divide(args[0], args[1])
            else if (std.mem.eql(u8, op, "fma"))
                fma.d48_fma(args[0], args[1], args[2])
            else if (std.mem.eql(u8, op, "sqrt"))
                sqrtm.d48_sqrt(args[0])
            else if (std.mem.eql(u8, op, "rta"))
                rti.d48_roundToIntegralTiesToAway(args[0])
            else if (std.mem.eql(u8, op, "rtn"))
                rti.d48_roundToIntegralTowardNegative(args[0])
            else
                return error.UnknownOp;
            ok = sameD48(got, d48(expected));
            if (report and !ok and failures < 20) {
                var buf: [128]u8 = undefined;
                std.debug.print("D48 FAIL: {s}  got {s}\n", .{ line, show(&buf, got) });
            }
        }
        if (!ok) failures += 1;
    }
    return .{ total, failures };
}

test "matchesPythonDecimalPrec48Oracle" {
    const a = t.allocator;
    const text = try s.readResource(a, "resources/d48/ops.txt");
    defer a.free(text);
    var lines: std.ArrayList([]const u8) = .empty;
    defer lines.deinit(a);
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try lines.append(a, l);
    const res = try runVectors(lines.items, true);
    try t.expectEqual(@as(usize, 22_505), res[0]);
    try t.expectEqual(@as(usize, 0), res[1]);
}

// The gate's bite check: a corrupted expected value is reported.
test "corruptedExpectedValueIsReported" {
    const good = "mul -82004105643687E169 10000000000000E-325 -> -820041056436870000000000000E-156";
    const bad = "mul -82004105643687E169 10000000000000E-325 -> -820041056436870000000000001E-156";
    try t.expectEqual(@as(usize, 0), (try runVectors(&.{good}, false))[1]);
    try t.expectEqual(@as(usize, 1), (try runVectors(&.{bad}, false))[1]);
}

// MARK: - Zig prototype unit tests

fn f(comptime sign: bool, comptime qExp: i64, comptime coeff: []const u8) D48 {
    return d48((if (sign) "-" else "") ++ coeff ++ std.fmt.comptimePrint("E{d}", .{qExp}));
}

const NINES48 = "9" ** 48;

test "packUnpackSignQExpThreeLimbs" {
    const a = f(true, -1234, NINES48);
    try t.expectEqual(@as(i64, -1234), d48m.d48_qExp(a));
    try t.expect(d48m.d48_signFlag(a));
    try t.expectEqual(@as(i64, 48), d48m.d48_digitLen(a));
    try t.expect(!d48m.d48_signFlag(d48m.d48_negated(a)));
    try t.expect(d48m.d48_isZero(d48m.D48_ZERO));
}

test "multiplyKeepsExactProductsRoundsWideOnes" {
    const z = d48m.d48_multiply(f(false, 2, "6"), f(true, 3, "7")); // 6e2 * -7e3 = -42e5
    try t.expect(d48m.d48_signFlag(z) and d48m.d48_qExp(z) == 5);
    try expectShow("-42E5", z);
    // (10^48 - 1)^2 = 10^96 - 2·10^48 + 1 → rounds to 99..98 (48 digits), qExp 48.
    const sq = d48m.d48_square(f(false, 0, NINES48));
    try t.expect(d48m.d48_digitLen(sq) == 48 and d48m.d48_qExp(sq) == 48);
    try expectShow("9" ** 47 ++ "8E48", sq);
    try expectShow("-9E0", d48m.d48_fromInt32(-9));
}

test "finalizeRoundsAndRescales" {
    // 49 nines → 10^48 after rounding → 10^47 at qExp 2.
    const p10 = struct {
        fn of(k: u32) u320 {
            return std.math.pow(u320, 10, k);
        }
    }.of;
    try expectShow("1" ++ "0" ** 47 ++ "E2", d48_finalize_320(false, 0, U320{ .v = p10(49) - 1 }, r.RESIDUE_EXACT));
    // 10^95 + 5·10^47: drop 48 → 10^47 (even), exactly half → keep; with a
    // sticky incoming residue → round up.
    const c = U320{ .v = p10(95) + 5 * p10(47) };
    try expectShow("1" ++ "0" ** 47 ++ "E48", d48_finalize_320(false, 0, c, r.RESIDUE_EXACT));
    try expectShow("1" ++ "0" ** 46 ++ "1E48", d48_finalize_320(false, 0, c, r.RESIDUE_LT_HALF));
}

test "cmpMagAlignsExponents" {
    try t.expectEqual(@as(i64, 1), d48_cmpMag(f(false, 2, "5"), f(false, 0, "5")));
    try t.expectEqual(@as(i64, 0), d48_cmpMag(f(false, 0, "12"), f(false, -1, "120")));
    try t.expectEqual(@as(i64, -1), d48_cmpMag(f(true, 0, "3"), f(false, 0, "9")));
    try t.expectEqual(@as(i64, 1), d48_cmpMag(f(false, 100000, "1"), f(false, -100000, "7"))); // huge gap
    try t.expectEqual(@as(i64, -1), d48_cmpMag(d48m.D48_ZERO, f(false, -100000, "7")));
    try t.expectEqual(@as(i64, 0), d48_cmpMag(d48m.D48_ZERO, d48m.D48_ZERO));
}

test "fmaBasicCancellationAndWorstCaseSum" {
    try expectShow("17E0", fma.d48_fma(f(false, 0, "3"), f(false, 0, "4"), f(false, 0, "5")));
    try t.expect(d48m.d48_isZero(fma.d48_fma(f(false, 0, "3"), f(false, 0, "4"), f(true, 0, "12"))));
    // x = y = c = 10^48 - 1 at every exponent gap: the like-sign sum stays < 10^96.
    const nines = f(false, 0, NINES48);
    var gap: i64 = -200;
    while (gap <= 200) : (gap += 1) {
        const cg = d48m.d48_fromSignQExp_160(false, gap, d48m.d48_u160(nines));
        try t.expectEqual(@as(i64, 48), d48m.d48_digitLen(fma.d48_fma(nines, nines, cg)));
    }
}

test "dividePadsExactQuotientsTo48Digits" {
    try expectShow("2" ++ "0" ** 47 ++ "E-47", div.d48_divide(f(false, 0, "6"), f(false, 0, "3"))); // 2·10^47 at qExp -47
    try expectShow("3" ** 48 ++ "E-48", div.d48_divide(f(false, 0, "1"), f(false, 0, "3")));
    try expectShow("-" ++ "6" ** 47 ++ "7E-48", div.d48_divide(f(false, 0, "2"), f(true, 0, "3")));
}

test "squareRoot" {
    try t.expectEqual(@as(i64, 0), d48m.d48_sciExp(sqrtm.d48_sqrt(f(false, 0, "4"))));
    try t.expect(d48m.d48_isZero(sqrtm.d48_sqrt(d48m.D48_ZERO)));
    try expectShow("141421356237309504880168872420969807856967187538E-47", sqrtm.d48_sqrt(f(false, 0, "2")));
}

test "roundToIntegralAndToLong" {
    try expectShow("3E0", rti.d48_roundToIntegralTiesToAway(f(false, -1, "25")));
    try expectShow("-3E0", rti.d48_roundToIntegralTiesToAway(f(true, -1, "25")));
    try expectShow("2E0", rti.d48_roundToIntegralTowardNegative(f(false, -1, "27")));
    try expectShow("-3E0", rti.d48_roundToIntegralTowardNegative(f(true, -1, "21")));
    try t.expect(d48m.d48_isZero(rti.d48_roundToIntegralTiesToAway(f(false, -200, "7"))));
    try expectShow("-1E0", rti.d48_roundToIntegralTowardNegative(f(true, -200, "7")));
    try t.expectEqual(@as(i64, 0), rti.d48_toLongOrMin(d48m.D48_ZERO));
    try t.expectEqual(@as(i64, 500), rti.d48_toLongOrMin(f(false, 2, "5")));
    try t.expectEqual(@as(i64, -42), rti.d48_toLongOrMin(f(true, 0, "42")));
    try t.expectEqual(@as(i64, std.math.minInt(i64)), rti.d48_toLongOrMin(f(false, -1, "25")));
    try t.expectEqual(@as(i64, 1), rti.d48_toLongOrMin(f(false, -2, "100")));
    try t.expectEqual(@as(i64, std.math.minInt(i64)), rti.d48_toLongOrMin(f(true, 0, "9223372036854775808"))); // -2^63 itself
}
