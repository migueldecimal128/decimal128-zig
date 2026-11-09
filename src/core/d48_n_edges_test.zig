//! pown / rootn at the i64 edges of n (D48ZigWorkOrder.md Z-8; Rust
//! d48_n_edges.rs). Zig's n is i64, so n = minInt(i64) must follow the rules --
//! overflow, full underflow, ±1 at the preferred exponent, the rootn chain --
//! with no panic in Debug and no wrapped arithmetic in ReleaseFast. D38 and the
//! prototype panicked here in Debug; D38 crashed and the prototype returned
//! pown(0.5, minInt) = 1 in ReleaseFast (Phase 0b). Expected values are written
//! out from the rules; the rootn values are Python decimal at 120 digits,
//! rounded to 34 in each mode (Rust's values). No corpus lines: the 32-bit-n
//! ports (C, Java, Kotlin, C#) can't read them.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const Round = @import("round.zig").Round;
const d128_parse = @import("d128_parse.zig").d128_parse;
const printm = @import("d128_print.zig");
const pownm = @import("d128_pown.zig");
const rootnm = @import("d128_rootn.zig");
const cmpMagFnzFnz = @import("d128_arith_compare.zig").cmpMagFnzFnz;
const Context = @import("context.zig").Context;
const Flags = @import("flags.zig").Flags;

const MIN: i64 = std.math.minInt(i64);
const MAX: i64 = std.math.maxInt(i64);

const Mode = struct { name: []const u8, rnd: Round };
const MODES = [_]Mode{
    .{ .name = "TIES_TO_EVEN", .rnd = Round.ROUND_TIES_TO_EVEN },
    .{ .name = "TIES_TO_AWAY", .rnd = Round.ROUND_TIES_TO_AWAY },
    .{ .name = "TOWARD_ZERO", .rnd = Round.ROUND_TOWARD_ZERO },
    .{ .name = "TOWARD_POSITIVE", .rnd = Round.ROUND_TOWARD_POSITIVE },
    .{ .name = "TOWARD_NEGATIVE", .rnd = Round.ROUND_TOWARD_NEGATIVE },
};

fn dec(s: []const u8) D128 {
    var v: D128 = undefined;
    if (!d128_parse(s, &v)) std.debug.panic("bad literal {s}", .{s});
    return v;
}

/// Overflow by mode for a result of the given sign.
fn overflow(neg: bool, mode: []const u8) D128 {
    const towardInf = if (std.mem.startsWith(u8, mode, "TIES"))
        true
    else if (std.mem.eql(u8, mode, "TOWARD_ZERO"))
        false
    else if (std.mem.eql(u8, mode, "TOWARD_POSITIVE"))
        !neg
    else
        neg;
    if (towardInf) return dec(if (neg) "-Infinity" else "Infinity");
    return dec(if (neg) "-9.999999999999999999999999999999999E+6144" else "9.999999999999999999999999999999999E+6144");
}

/// Full underflow by mode for a result of the given sign.
fn underflow(neg: bool, mode: []const u8) D128 {
    const away = if (std.mem.eql(u8, mode, "TOWARD_POSITIVE"))
        !neg
    else if (std.mem.eql(u8, mode, "TOWARD_NEGATIVE"))
        neg
    else
        false;
    if (away) return dec(if (neg) "-1E-6176" else "1E-6176");
    return dec(if (neg) "-0E-6176" else "0E-6176");
}

const Bad = struct {
    count: usize = 0,
    fn check(self: *Bad, what: []const u8, x: []const u8, mode: []const u8, got: D128, want: D128) void {
        if (d.d128_bitwiseEQ(got, want)) return;
        self.count += 1;
        var g: [64]u8 = undefined;
        var w: [64]u8 = undefined;
        const gn = printm.d128_format(got, printm.FORMAT_AUTO, &g);
        const wn = printm.d128_format(want, printm.FORMAT_AUTO, &w);
        std.debug.print("{s}({s}) {s}: got {s}, want {s}\n", .{ what, x, mode, g[0..@intCast(gn)], w[0..@intCast(wn)] });
    }
};

test "pown at the i64 edges" {
    var bad = Bad{};
    for (MODES) |m| {
        // n = minInt (even, negative), minInt + 1 (odd, negative), maxInt (odd,
        // positive). |x| > 1: x^(negative) underflows, x^(positive) overflows;
        // |x| < 1 the other way round. Odd n keeps a negative base's sign.
        for ([_][]const u8{ "2", "-2", "0.5", "-0.5" }) |x| {
            const negBase = x[0] == '-';
            const big = (if (negBase) x[1] else x[0]) != '0'; // |x| > 1
            const xd = dec(x);
            const nMin = pownm.d128_pown_rnd(xd, MIN, m.rnd);
            const nMin1 = pownm.d128_pown_rnd(xd, MIN + 1, m.rnd);
            const nMax = pownm.d128_pown_rnd(xd, MAX, m.rnd);
            if (big) {
                bad.check("pown MIN", x, m.name, nMin, underflow(false, m.name));
                bad.check("pown MIN+1", x, m.name, nMin1, underflow(negBase, m.name));
                bad.check("pown MAX", x, m.name, nMax, overflow(negBase, m.name));
            } else {
                bad.check("pown MIN", x, m.name, nMin, overflow(false, m.name));
                bad.check("pown MIN+1", x, m.name, nMin1, overflow(negBase, m.name));
                bad.check("pown MAX", x, m.name, nMax, underflow(negBase, m.name));
            }
        }
        // |x| = 1: ±1 at the preferred exponent n·Q(x), clamped to [−33, 0].
        bad.check("pown MIN", "1", m.name, pownm.d128_pown_rnd(dec("1"), MIN, m.rnd), dec("1"));
        bad.check("pown MIN", "1.00", m.name, pownm.d128_pown_rnd(dec("1.00"), MIN, m.rnd), dec("1"));
        bad.check("pown MAX", "1.00", m.name, pownm.d128_pown_rnd(dec("1.00"), MAX, m.rnd), dec("1.000000000000000000000000000000000"));
        bad.check("pown MIN", "-1", m.name, pownm.d128_pown_rnd(dec("-1"), MIN, m.rnd), dec("1"));
        bad.check("pown MIN+1", "-1", m.name, pownm.d128_pown_rnd(dec("-1"), MIN + 1, m.rnd), dec("-1"));
        // |x| = 10: an exact power of ten out of range.
        bad.check("pown MIN", "10", m.name, pownm.d128_pown_rnd(dec("10"), MIN, m.rnd), underflow(false, m.name));
        bad.check("pown MAX", "10", m.name, pownm.d128_pown_rnd(dec("10"), MAX, m.rnd), overflow(false, m.name));
        // An exact negative power with a huge |n| is not exact (5^|n| is too wide).
        bad.check("pown MIN", "5", m.name, pownm.d128_pown_rnd(dec("5"), MIN, m.rnd), underflow(false, m.name));
    }
    try std.testing.expectEqual(@as(usize, 0), bad.count);
}

test "pown at the i64 edges signals flags" {
    var f1 = Flags.new();
    var c1 = Context.ieee754(&f1);
    const r1 = pownm.d128_pown_ctx(dec("2"), MIN, &c1);
    try std.testing.expect(d.d128_isZER(r1) and c1.isSet(.UNDERFLOW) and c1.isSet(.INEXACT));
    var f2 = Flags.new();
    var c2 = Context.ieee754(&f2);
    const r2 = pownm.d128_pown_ctx(dec("2"), MAX, &c2);
    try std.testing.expect(d.d128_isINF(r2) and c2.isSet(.OVERFLOW) and c2.isSet(.INEXACT));
}

test "rootn at minInt(i64)" {
    // x^(−1/2^63): 63 square roots then 1/z, in D48, rounded once.
    const Want = struct { x: []const u8, by: [5][]const u8 };
    const want = [_]Want{
        .{ .x = "2", .by = .{ "0.9999999999999999999248488320984705", "0.9999999999999999999248488320984705", "0.9999999999999999999248488320984705", "0.9999999999999999999248488320984706", "0.9999999999999999999248488320984705" } },
        .{ .x = "0.5", .by = .{ "1.000000000000000000075151167901529", "1.000000000000000000075151167901529", "1.000000000000000000075151167901529", "1.000000000000000000075151167901530", "1.000000000000000000075151167901529" } },
        .{ .x = "100", .by = .{ "0.9999999999999999995007064479686237", "0.9999999999999999995007064479686237", "0.9999999999999999995007064479686236", "0.9999999999999999995007064479686237", "0.9999999999999999995007064479686236" } },
        .{ .x = "3", .by = .{ "0.9999999999999999998808882169906763", "0.9999999999999999998808882169906763", "0.9999999999999999998808882169906763", "0.9999999999999999998808882169906764", "0.9999999999999999998808882169906763" } },
    };
    var bad = Bad{};
    for (want) |w| {
        for (MODES, 0..) |m, i| bad.check("rootn MIN", w.x, m.name, rootnm.d128_rootn_rnd(dec(w.x), MIN, m.rnd), dec(w.by[i]));
    }
    for (MODES) |m| {
        // 1^(anything) = 1, through the exact rule (preferred exponent −0 = 0).
        bad.check("rootn MIN", "1", m.name, rootnm.d128_rootn_rnd(dec("1"), MIN, m.rnd), dec("1"));
        // Even root of a negative: invalid (NaN), as for any even n.
        if (!d.d128_isNAN(rootnm.d128_rootn_rnd(dec("-2"), MIN, m.rnd))) {
            bad.count += 1;
            std.debug.print("rootn(-2, MIN) {s}: not NaN\n", .{m.name});
        }
        // An odd n of extreme size takes the pow path: |x|^(1/n) stays next to 1.
        const r = rootnm.d128_rootn_rnd(dec("2"), MAX, m.rnd);
        if (!(d.d128_isFNZ(r) and (cmpMagFnzFnz(r, dec("1")) >= 0) and (cmpMagFnzFnz(r, dec("1.000000000000000001")) <= 0))) {
            bad.count += 1;
            std.debug.print("rootn(2, MAX) {s}: out of range\n", .{m.name});
        }
    }
    try std.testing.expectEqual(@as(usize, 0), bad.count);
}
