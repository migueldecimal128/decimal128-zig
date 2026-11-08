//! W96: the 96-digit slow-path domain of the D48 rounding-boundary test
//! (D48ZigPrototypeWorkOrder.md Phase 6b). Same contract as D48 (finite, no −0,
//! unbounded qExp, ties-to-even) with a u320 coefficient below 10^96. Products and
//! scaled quotients are exact in u640 and use native u640 division (bit-serial,
//! slow): W96 runs only when a D48 result is too close to a rounding boundary.
//!
//! Also here, shared by the D48 fast paths: the boundary test itself
//! (`ambiguous`), the decimal128 rounding of a W96 value, and the exact-result
//! emitter (`exactWithPreferred`).

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const finalize = @import("finalize.zig");
const U128 = @import("../primitive/u128.zig").U128;
const U256 = @import("../primitive/u256.zig").U256;
const n320 = @import("../primitive/u320_native.zig");
const recip320 = @import("../primitive/div_pow10_recipmul320.zig");
const verify = @import("../verify.zig").verify;

pub const W96 = struct {
    sign: bool,
    qExp: i64,
    coeff: u320, // < 10^96; 0 only for the canonical zero

    pub const ZERO = W96{ .sign = false, .qExp = 0, .coeff = 0 };
};

const POW10_640: [193]u640 = blk: {
    @setEvalBranchQuota(10000);
    var t: [193]u640 = undefined;
    var p: u640 = 1;
    for (0..193) |i| {
        t[i] = p;
        if (i < 192) p *= 10;
    }
    break :blk t;
};

fn pow10_640(k: i64) u640 {
    verify((k >= 0) and (k <= 192), "");
    return POW10_640[@intCast(k)];
}

fn digitLen_640(x: u640) i64 {
    if (x == 0) return 0;
    const bits: i64 = 640 - @as(i64, @clz(x));
    const lo = (bits * 1233) >> 12;
    return if (x < POW10_640[@intCast(lo)]) lo else lo + 1;
}

fn residueOf(rem: u640, divisor: u640) Residue {
    if (rem == 0) return residue.RESIDUE_EXACT;
    const twice = rem << 1; // divisor <= 10^192 < 2^639
    if (twice < divisor) return residue.RESIDUE_LT_HALF;
    if (twice == divisor) return residue.RESIDUE_HALF;
    return residue.RESIDUE_GT_HALF;
}

/// Round (sign, qExp, p, res) to at most 96 digits, ties-to-even.
pub fn round640(sign: bool, qExp: i64, p: u640, res: Residue) W96 {
    var q = p;
    var e = qExp;
    var r = res;
    const len = digitLen_640(p);
    if (len > 96) {
        const k = len - 96;
        const dv = pow10_640(k);
        r = residue.residueMerge(residueOf(p % dv, dv), res);
        q = p / dv;
        e += k;
    }
    const up = (r == residue.RESIDUE_GT_HALF) or ((r == residue.RESIDUE_HALF) and ((q & 1) != 0));
    q += @intFromBool(up);
    if (q == POW10_640[96]) {
        q = POW10_640[95];
        e += 1;
    }
    if (q == 0) return W96.ZERO;
    return .{ .sign = sign, .qExp = e, .coeff = @intCast(q) };
}

pub fn fromD128(x: D128) W96 {
    if (d.d128_isZER(x)) return W96.ZERO;
    return .{ .sign = d.d128_signFlag(x), .qExp = d.d128_qExp(x), .coeff = d.d128_u128(x).v };
}

pub fn fromD48(x: D48) W96 {
    if (d48mod.d48_isZero(x)) return W96.ZERO;
    return .{ .sign = d48mod.d48_signFlag(x), .qExp = d48mod.d48_qExp(x), .coeff = d48mod.d48_u320(x) };
}

pub fn fromInt(v: i64) W96 {
    if (v == 0) return W96.ZERO;
    return .{ .sign = v < 0, .qExp = 0, .coeff = @abs(v) };
}

pub fn negated(x: W96) W96 {
    if (x.coeff == 0) return x;
    return .{ .sign = !x.sign, .qExp = x.qExp, .coeff = x.coeff };
}

pub fn digitLen(x: W96) i64 {
    return n320.digitLen_320(x.coeff);
}

/// Exponent of the leading digit (x = c.ccc × 10^sciExp).
pub fn sciExp(x: W96) i64 {
    return x.qExp + digitLen(x) - 1;
}

pub fn mul(x: W96, y: W96) W96 {
    if ((x.coeff == 0) or (y.coeff == 0)) return W96.ZERO;
    return round640(x.sign != y.sign, x.qExp + y.qExp, @as(u640, x.coeff) * y.coeff, residue.RESIDUE_EXACT);
}

pub fn square(x: W96) W96 {
    return mul(x, x);
}

pub fn div(x: W96, y: W96) W96 {
    verify(y.coeff != 0, "");
    if (x.coeff == 0) return W96.ZERO;
    // N = x·10^scale has 96 + len(y) <= 192 digits, so N/y has 96–97 digits.
    const scale = 96 - digitLen(x) + digitLen(y);
    const num = @as(u640, x.coeff) * pow10_640(scale);
    const dv: u640 = y.coeff;
    return round640(x.sign != y.sign, x.qExp - y.qExp - scale, num / dv, residueOf(num % dv, dv));
}

pub fn add(x: W96, y: W96) W96 {
    if (x.coeff == 0) return y;
    if (y.coeff == 0) return x;
    // m has the larger qExp; shift it left (up to 192 digits), n right if needed.
    const m = if (x.qExp >= y.qExp) x else y;
    const n = if (x.qExp >= y.qExp) y else x;
    const gap = m.qExp - n.qExp;
    const shift = @min(gap, 192 - digitLen(m));
    const a = @as(u640, m.coeff) * pow10_640(shift);
    const q = m.qExp - shift;
    const rest = gap - shift;
    var b: u640 = n.coeff;
    var res: Residue = residue.RESIDUE_EXACT;
    if (rest > 96) {
        b = 0; // n < 10^96 <= 10^(rest−1): under half a unit
        res = residue.RESIDUE_LT_HALF;
    } else if (rest > 0) {
        const dv = pow10_640(rest);
        res = residueOf(b % dv, dv);
        b = b / dv;
    }
    if (m.sign == n.sign) return round640(m.sign, q, a + b, res);
    if (rest > 0) {
        // a >= 10^191 > b: m dominates. A dropped tail of n makes the difference
        // one unit smaller plus the complementary fraction.
        if (res == residue.RESIDUE_EXACT) return round640(m.sign, q, a - b, res);
        return round640(m.sign, q, a - b - 1, residue.residueSubtractionInverse(res));
    }
    if (a == b) return W96.ZERO;
    if (a > b) return round640(m.sign, q, a - b, residue.RESIDUE_EXACT);
    return round640(n.sign, q, b - a, residue.RESIDUE_EXACT);
}

pub fn sub(x: W96, y: W96) W96 {
    return add(x, negated(y));
}

pub fn sqrt(x: W96) W96 {
    verify(!x.sign, "");
    if (x.coeff == 0) return W96.ZERO;
    // Radicand with 191–192 digits and an even exponent: a 96-digit floor root.
    var scale = 192 - digitLen(x);
    if (((x.qExp - scale) & 1) != 0) scale -= 1;
    const r = @as(u640, x.coeff) * pow10_640(scale);
    const s: u640 = std.math.sqrt(r);
    const rem = r - s * s; // 0 <= rem <= 2s
    const res = if (rem == 0) residue.RESIDUE_EXACT else if (rem <= s) residue.RESIDUE_LT_HALF else residue.RESIDUE_GT_HALF;
    return round640(false, @divExact(x.qExp - scale, 2), s, res);
}

/// Round a W96 value once into decimal128. `inexact` forces the residue below the
/// last digit to be nonzero (a W96 value from inexact ops whose tail is zero).
pub fn toD128(x: W96, rounding: Round, ctxnull: ?*Context) D128 {
    if (x.coeff == 0) return finalize.finalize_128_ctxnull(false, 0, U128{ .v = 0 }, residue.RESIDUE_EXACT, rounding, ctxnull);
    const len = digitLen(x);
    if (len <= 48) {
        return finalize.finalize_256_ctxnull(x.sign, x.qExp, U256{ .v = @intCast(x.coeff) }, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    const qr = recip320.divPow10_q320res_320_recipmul(x.coeff, len - 48);
    return finalize.finalize_256_ctxnull(x.sign, x.qExp + len - 48, U256{ .v = @intCast(qr.quot) }, qr.residue, rounding, ctxnull);
}

/// toD128 for a value known to be inexact: pad the coefficient to 96 digits first,
/// so the decimal128 result has a full 34-digit coefficient (an inexact result
/// carries the minimum exponent).
pub fn toD128Inexact(x: W96, rounding: Round, ctxnull: ?*Context) D128 {
    const len = digitLen(x);
    if ((x.coeff == 0) or (len >= 96)) return toD128(x, rounding, ctxnull);
    const pad = 96 - len;
    return toD128(.{ .sign = x.sign, .qExp = x.qExp - pad, .coeff = x.coeff * n320.pow10_320(pad) }, rounding, ctxnull);
}

/// e^u for |u| < 10^−60: 1 + u, below any fixed width but decided by u's sign.
/// Rounds 1⁺ (just above one) or 1⁻ (just below) into decimal128.
pub fn onePlusTiny(positive: bool, rounding: Round, ctxnull: ?*Context) D128 {
    if (positive) {
        return finalize.finalize_128_ctxnull(false, -33, U128{ .v = n320.pow10_320(33) }, residue.RESIDUE_LT_HALF, rounding, ctxnull);
    }
    return finalize.finalize_128_ctxnull(false, -34, U128{ .v = n320.pow10_320(34) - 1 }, residue.RESIDUE_GT_HALF, rounding, ctxnull);
}

// MARK: - Boundary test (shared by D48 and W96)

/// True if a value R = coeff·10^qExp, known only to within ±e units of its last
/// digit, could round differently into decimal128 than R itself: the digits that
/// rounding drops (to 34 digits, or further in the subnormal range) lie within e
/// of 0, of half a unit, or of a whole unit. e == 0 means R is exact.
pub fn ambiguous(coeff: u320, qExp: i64, e: u320) bool {
    if ((coeff == 0) or (e == 0)) return false;
    const len = n320.digitLen_320(coeff);
    var drop = len - 34;
    if (qExp + drop < -6176) drop = -6176 - qExp;
    if (drop <= 0) return true; // R is representable, the true value is not
    if (drop > 96) return coeff <= e; // far below half a unit unless ~0
    const unit = n320.pow10_320(drop);
    const tail = coeff - recip320.divPow10_q320res_320_recipmul(coeff, drop).quot * unit;
    const half = unit / 2;
    const toHalf = if (tail > half) tail - half else half - tail;
    return (tail <= e) or (unit - tail <= e) or (toHalf <= e);
}

/// Move a W96 value onto its nearest rounding point (the 34-digit or subnormal
/// grid point, or the midpoint between two): for a result taken to be exact there.
pub fn snap(x: W96) W96 {
    if (x.coeff == 0) return x;
    const len = n320.digitLen_320(x.coeff);
    var drop = len - 34;
    if (x.qExp + drop < -6176) drop = -6176 - x.qExp;
    if ((drop <= 0) or (drop > 95)) return x;
    const unit = n320.pow10_320(drop);
    const base = recip320.divPow10_q320res_320_recipmul(x.coeff, drop).quot * unit;
    const tail = x.coeff - base;
    const half = unit / 2;
    const target: u640 = if (tail < half / 2) base else if (tail < half + half / 2) base + half else base + unit;
    return round640(x.sign, x.qExp, target, residue.RESIDUE_EXACT);
}

/// Emit an exact result c·10^q (c with trailing zeros stripped) at the exponent
/// closest to `preferred`: pad zeros toward it, at most to 34 digits and not below
/// Etiny (IEEE 754-2019 §5.2 / the D128 ops' preferred-exponent rule).
pub fn exactWithPreferred(sign: bool, cIn: u128, qIn: i64, preferred: i64, rounding: Round, ctxnull: ?*Context) D128 {
    var c = cIn;
    var q = qIn;
    if (preferred < q) {
        const len: i64 = n320.digitLen_320(c);
        var pad = @min(q - preferred, 34 - len);
        if (q > -6176) pad = @min(pad, q + 6176) else pad = 0;
        if (pad > 0) {
            c *= @intCast(n320.pow10_320(pad));
            q -= pad;
        }
    }
    return finalize.finalize_128_ctxnull(sign, q, U128{ .v = c }, residue.RESIDUE_EXACT, rounding, ctxnull);
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const VECTORS = @embedFile("w96_vectors.txt");

fn parse(tok: []const u8) W96 {
    if (std.mem.eql(u8, tok, "0")) return W96.ZERO;
    const neg = tok[0] == '-';
    const body = if (neg) tok[1..] else tok;
    const ePos = std.mem.indexOfScalar(u8, body, 'E').?;
    const c = std.fmt.parseInt(u320, body[0..ePos], 10) catch unreachable;
    const q = std.fmt.parseInt(i64, body[ePos + 1 ..], 10) catch unreachable;
    return .{ .sign = neg, .qExp = q, .coeff = c };
}

fn same(got: W96, want: W96) bool {
    if (want.coeff == 0) return got.coeff == 0;
    return (got.sign == want.sign) and (got.qExp == want.qExp) and (got.coeff == want.coeff);
}

test "w96 matches the Python decimal prec=96 oracle" {
    var lines = std.mem.splitScalar(u8, VECTORS, '\n');
    var checked: usize = 0;
    var failures: usize = 0;
    while (lines.next()) |line| {
        if ((line.len == 0) or (line[0] == '#')) continue;
        var it = std.mem.tokenizeScalar(u8, line, ' ');
        const op = it.next().?;
        const wanted = [_][]const u8{ "add", "sub", "mul", "sqr", "div", "sqrt" };
        const known = for (wanted) |w| {
            if (std.mem.eql(u8, op, w)) break true;
        } else false;
        if (!known) continue; // fma / rti / cmp / tol are D48-only
        var args: [3]W96 = undefined;
        var na: usize = 0;
        var want: W96 = undefined;
        while (it.next()) |tok| {
            if (std.mem.eql(u8, tok, "->")) {
                want = parse(it.next().?);
                break;
            }
            args[na] = parse(tok);
            na += 1;
        }
        const got: W96 = if (std.mem.eql(u8, op, "add"))
            add(args[0], args[1])
        else if (std.mem.eql(u8, op, "sub"))
            sub(args[0], args[1])
        else if (std.mem.eql(u8, op, "mul"))
            mul(args[0], args[1])
        else if (std.mem.eql(u8, op, "sqr"))
            square(args[0])
        else if (std.mem.eql(u8, op, "div"))
            div(args[0], args[1])
        else
            sqrt(args[0]);
        checked += 1;
        if (!same(got, want)) {
            failures += 1;
            if (failures <= 5) std.debug.print("W96 FAIL: {s}\n", .{line});
        }
    }
    try expect(checked > 3500); // 3,724 add/sub/mul/sqr/div/sqrt vectors
    try expectEqual(@as(usize, 0), failures);
}

test "ambiguous: tails near 0, half and a unit" {
    const p47 = n320.pow10_320(47);
    // 48 digits at qExp −47: drops 14 digits, unit 10^14.
    try expect(!ambiguous(p47 + 123_456_789_012, -47, 100)); // tail far from all three
    try expect(ambiguous(p47 + 50, -47, 100)); // near 0
    try expect(ambiguous(p47 + 50_000_000_000_000 - 3, -47, 100)); // near half
    try expect(ambiguous(p47 + 99_999_999_999_990, -47, 100)); // near the next unit
    try expect(!ambiguous(p47 + 50, -47, 0)); // exact values are never ambiguous
}
