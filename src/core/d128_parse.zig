//! decimal128 string parser: finite decimals (with `.`, exponent, `_`
//! separators), Infinity, and (s/q)NaN with payload. Byte-cursor over a slice;
//! reads past the end return 0. Accumulators are u64 (a 19-digit chunk fits u64
//! exactly), so no signed-overflow concern. Also hosts d38_parse.

const std = @import("std");
const a = @import("d128_constants.zig");
const d = @import("d128.zig");
const D128 = d.D128;
const d38mod = @import("d38.zig");
const D38 = d38mod.D38;
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const ps = @import("parse_status.zig");
const ParseStatus = ps.ParseStatus;
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const arith = @import("../primitive/u128_arith.zig");
const mulPow10_128_128 = @import("../primitive/mul_pow10.zig").mulPow10_128_128;
const ushr_64_64 = @import("../primitive/tier0.zig").ushr_64_64;
const finalize = @import("finalize.zig");
const U128 = @import("../primitive/u128.zig").U128;
const verify = @import("../verify.zig").verify;
const impossible = @import("../verify.zig").impossible;

inline fn imax(x: i64, y: i64) i64 {
    return if (x > y) x else y;
}

const D128ParseResult = struct { status: ParseStatus, value: D128 };
const FiniteParseResult = struct { status: ParseStatus, sign: bool, qExp: i64, coeff: U128, res: Residue };

fn parseSuccess(value: D128) D128ParseResult {
    return .{ .status = .SUCCESS, .value = value };
}
fn parseFailure(status: ParseStatus) D128ParseResult {
    return .{ .status = status, .value = d.D128_QNAN0 };
}
fn finiteFailure(status: ParseStatus) FiniteParseResult {
    return .{ .status = status, .sign = false, .qExp = 0, .coeff = U128{ .v = 0 }, .res = residue.RESIDUE_EXACT };
}

// MARK: - Byte cursor (reads past the end return 0)

const Txt = struct {
    s: []const u8,
    i: usize,

    fn nextChar(t: *Txt) u8 {
        if (t.i >= t.s.len) return 0;
        const c = t.s[t.i];
        t.i += 1;
        return c;
    }
    fn nextCharLowercase(t: *Txt) u8 {
        if (t.i >= t.s.len) return 0;
        const c = t.s[t.i];
        t.i += 1;
        return c | 0x20;
    }
};

// MARK: - Finite parser

fn parseFiniteValueText(sign: bool, chFirst: u8, txt: *Txt, maxDigitLen: i64) FiniteParseResult {
    var res: Residue = residue.RESIDUE_EXACT;
    var hasCoefficientDigit = false;
    var significantDigitCount: i64 = 0;
    var hasDot = false;
    var expSign = false;

    var ch = chFirst;
    verify(ch != 0, "");
    var chPrev: u8 = 0;

    var fractionalDigitCount: i64 = 0;
    var exp: i64 = 0;
    var accumulator: u64 = 0;
    var first19accumulator: u64 = 0;
    var remainingDigitCount: i64 = 0;

    while (((ch >= a.ascii_0) and (ch <= a.ascii_9)) or (ch == a.ascii_dot) or (ch == a.ascii_underbar)) {
        if ((ch >= a.ascii_0) and (ch <= a.ascii_9)) {
            const digit: i64 = ch - a.ascii_0;
            hasCoefficientDigit = true;
            significantDigitCount += if ((significantDigitCount + digit) == 0) 0 else 1;
            if (significantDigitCount < maxDigitLen + 1) {
                if (significantDigitCount < 20) {
                    accumulator = accumulator * 10 + @as(u64, @intCast(digit));
                } else if (significantDigitCount == 20) {
                    first19accumulator = accumulator;
                    accumulator = @intCast(digit);
                    remainingDigitCount = 1;
                } else {
                    accumulator = accumulator * 10 + @as(u64, @intCast(digit));
                    remainingDigitCount += 1;
                }
            } else if (significantDigitCount == maxDigitLen + 1) {
                res = residue.residueFromDecimalDigit(digit);
            } else {
                res = residue.residueMerge(res, residue.residueFromDecimalDigit(digit));
            }
            fractionalDigitCount += if (hasDot) 1 else 0;
        } else if (ch == a.ascii_dot) {
            if (hasDot) return finiteFailure(.DOUBLE_DOT);
            if (chPrev == a.ascii_underbar) return finiteFailure(.INVALID_UNDERSCORE_LOCATION);
            hasDot = true;
        } else if (ch == a.ascii_underbar) {
            if ((chPrev < a.ascii_0) or (chPrev > a.ascii_9)) {
                return finiteFailure(.INVALID_UNDERSCORE_LOCATION);
            }
        } else {
            impossible("cannot be here");
        }
        chPrev = ch;
        ch = txt.nextChar();
    }
    if (!hasCoefficientDigit) {
        return finiteFailure(.NO_COEFFICIENT_DIGIT);
    }
    if (chPrev == a.ascii_underbar) return finiteFailure(.INVALID_UNDERSCORE_LOCATION);
    if ((ch | 0x20) == a.ascii_e) {
        if (chPrev == a.ascii_underbar) return finiteFailure(.INVALID_UNDERSCORE_LOCATION);
        chPrev = ch;
        ch = txt.nextChar();
        if ((ch == a.ascii_minus) or (ch == a.ascii_plus)) {
            expSign = ch == a.ascii_minus;
            ch = txt.nextChar();
        }
        var hasExpDigit = false;
        var expSignificantDigitCount: i64 = 0;
        while (((ch >= a.ascii_0) and (ch <= a.ascii_9)) or (ch == a.ascii_underbar)) {
            if ((ch >= a.ascii_0) and (ch <= a.ascii_9)) {
                hasExpDigit = true;
                const eDigit: i64 = ch - a.ascii_0;
                expSignificantDigitCount += if ((expSignificantDigitCount | eDigit) == 0) 0 else 1;
                exp = exp *% 10 +% eDigit; // wrapping: value discarded when > 4 digits
            } else {
                if ((chPrev < a.ascii_0) or (chPrev > a.ascii_9)) {
                    return finiteFailure(.INVALID_UNDERSCORE_LOCATION);
                }
            }
            chPrev = ch;
            ch = txt.nextChar();
        }
        if (chPrev == a.ascii_underbar) return finiteFailure(.INVALID_UNDERSCORE_LOCATION);
        if (!hasExpDigit) return finiteFailure(.NO_EXPONENT_DIGIT);
        if (expSignificantDigitCount > 4) {
            exp = 9999;
        }
    }
    if (ch != 0) {
        return finiteFailure(.UNEXPECTED_CHAR);
    }

    const signedExp: i64 = if (expSign) -exp else exp;
    const qExp = signedExp - fractionalDigitCount + imax(0, significantDigitCount - maxDigitLen);

    var coeff: U128 = undefined;
    if (first19accumulator == 0) {
        coeff = U128{ .v = accumulator };
    } else {
        coeff = mulPow10_128_128(@bitCast(first19accumulator), 0, remainingDigitCount);
        coeff = arith.add_128_128x128(coeff.dw0(), coeff.dw1(), @bitCast(accumulator), 0);
    }

    return .{ .status = .SUCCESS, .sign = sign, .qExp = qExp, .coeff = coeff, .res = res };
}

// MARK: - Infinity / NaN parsers

const infinityBytes: i64 = @as(i64, a.ascii_i) | (@as(i64, a.ascii_n) << 8) | (@as(i64, a.ascii_f) << 16) |
    (@as(i64, a.ascii_i) << 24) | (@as(i64, a.ascii_n) << 32) | (@as(i64, a.ascii_i) << 40) |
    (@as(i64, a.ascii_t) << 48) | (@as(i64, a.ascii_y) << 56);

fn parseInfinityText(sign: bool, chFirst: u8, txt: *Txt) D128ParseResult {
    var ch = chFirst | 0x20;
    var chPrev: u8 = 0;
    var i: i64 = 0;
    while (i < 8) {
        const target: u8 = @intCast(ushr_64_64(infinityBytes, i << 3) & 0x7F);
        if (ch != target) {
            if (ch == 0) {
                break;
            } else {
                return parseFailure(.FAILURE_PARSING_INFINITY);
            }
        }
        chPrev = ch;
        ch = txt.nextCharLowercase();
        i += 1;
    }
    if ((ch != 0) or ((chPrev != a.ascii_f) and (chPrev != a.ascii_y))) {
        return parseFailure(.FAILURE_PARSING_INFINITY);
    }
    return parseSuccess(d.d128_infinity(sign));
}

// Parse "NaN", "qNaN" or "sNaN" (case-insensitive) with an optional decimal
// payload. The payload may be written bare (NaN123) or parenthesised
// (NaN(123)); the two spellings produce bit-identical values.
//
// The parenthesised form is positional and balanced: the '(' must follow the
// word immediately, at least one digit must appear, and the ')' must be the
// last character of the input. So "NaN()", "NaN(1", "NaN(1]", "NaN(1)2(3)"
// and "NaN (1)" are all rejected, and "NaN[1]" / "NaN{1}" are not this form
// at all. The payload alphabet stays decimal digits -- this is a
// paren-tolerant spelling of our own payload syntax, not C strtod's
// NAN(n-char-sequence), which reads letters and underscores too.
//
// Rendering never emits parentheses: NaN(123) prints back as NaN123.
fn parseNanText(sign: bool, chFirst: u8, txt: *Txt) D128ParseResult {
    var ch = chFirst | 0x20;
    const hasS = ch == a.ascii_s;
    const hasQ = ch == a.ascii_q;
    if (hasS or hasQ) {
        ch = txt.nextCharLowercase();
    }
    if ((ch != a.ascii_n) or (txt.nextCharLowercase() != a.ascii_a) or (txt.nextCharLowercase() != a.ascii_n)) {
        return parseFailure(.FAILURE_PARSING_NAN);
    }
    var accumulator: u64 = 0;
    var first19accumulator: u64 = 0;
    var remainingDigitCount: i64 = 0;
    ch = txt.nextChar();
    const hasParen = ch == a.ascii_lParen;
    if (hasParen) {
        ch = txt.nextChar();
    }
    var payloadDigitCount: i64 = 0;
    // The loop stops ON the first non-digit rather than failing there, so the
    // terminating character is available to the balance check below.
    while ((ch >= a.ascii_0) and (ch <= a.ascii_9)) {
        if (payloadDigitCount < 33) {
            const digit: u64 = ch - a.ascii_0;
            if (payloadDigitCount < 19) {
                accumulator = accumulator * 10 + digit;
            } else if (payloadDigitCount == 19) {
                first19accumulator = accumulator;
                accumulator = digit;
                remainingDigitCount = 1;
            } else {
                accumulator = accumulator * 10 + digit;
                remainingDigitCount += 1;
            }
        } else {
            accumulator = 0;
            first19accumulator = 0;
            remainingDigitCount = 0;
        }
        payloadDigitCount += 1;
        ch = txt.nextChar();
    }
    if (hasParen) {
        // at least one digit, and the ')' must be the last character of the input
        if ((payloadDigitCount == 0) or (ch != a.ascii_rParen) or (txt.nextChar() != 0)) {
            return parseFailure(.FAILURE_PARSING_NAN);
        }
    } else if (ch != 0) {
        // unchanged: a bare payload runs to end of input
        return parseFailure(.FAILURE_PARSING_NAN);
    }
    var payload: U128 = undefined;
    if (first19accumulator == 0) {
        payload = U128{ .v = accumulator };
    } else {
        payload = mulPow10_128_128(@bitCast(first19accumulator), 0, remainingDigitCount);
        payload = arith.add_128_128x128(payload.dw0(), payload.dw1(), @bitCast(accumulator), 0);
    }
    return parseSuccess(d.d128_nan_64x64(sign, hasS, payload.dw0(), payload.dw1()));
}

// MARK: - Top-level dispatch

fn parseDec34_ctxnull(txt: *Txt, ctxnull: ?*Context) D128ParseResult {
    const chFirst = txt.nextChar();
    var ch = chFirst;
    const sign = ch == a.ascii_minus;
    if ((ch == a.ascii_plus) or (ch == a.ascii_minus)) {
        ch = txt.nextChar();
    }
    if (((ch >= a.ascii_0) and (ch <= a.ascii_9)) or (ch == a.ascii_dot)) {
        const r = parseFiniteValueText(sign, ch, txt, 34);
        if (r.status == .SUCCESS) {
            const rounding: Round = if (ctxnull) |c| c.round else Round.ROUND_TIES_TO_EVEN;
            const value = finalize.finalize_128_ctxnull(r.sign, r.qExp, r.coeff, r.res, rounding, ctxnull);
            return parseSuccess(value);
        }
        return parseFailure(r.status);
    }
    const chLower = ch | 0x20;
    if (chLower == a.ascii_i) {
        return parseInfinityText(sign, ch, txt);
    }
    if ((chLower == a.ascii_n) or (chLower == a.ascii_s) or (chLower == a.ascii_q)) {
        return parseNanText(sign, ch, txt);
    }
    if (chFirst == 0) {
        return parseFailure(.EMPTY_STRING);
    }
    return parseFailure(.INVALID_FORMAT);
}

// MARK: - Boundary API

pub fn d128_parse_ctxnull(s: []const u8, ctxnull: ?*Context, out: *D128) bool {
    var txt = Txt{ .s = s, .i = 0 };
    const r = parseDec34_ctxnull(&txt, ctxnull);
    if (r.status == .SUCCESS) {
        out.* = r.value;
        return true;
    }
    verify(d.d128_isNAN(r.value), "");
    _ = ctx_mod.ctxSignalInvalidOperationQNan(ctxnull, .PARSE_MALFORMED);
    return false;
}

pub fn d128_parse(s: []const u8, out: *D128) bool {
    return d128_parse_ctxnull(s, null, out);
}

pub fn d128_parse_ctx(s: []const u8, ctx: *Context, out: *D128) bool {
    return d128_parse_ctxnull(s, ctx, out);
}

pub fn d128_parseOrNaN(s: []const u8) D128 {
    var out: D128 = undefined;
    if (d128_parse(s, &out)) {
        return out;
    }
    return d.D128_QNAN0;
}

// MARK: - D38 parse (exact <= 38-digit coefficient form)

pub fn d38_parse(s: []const u8) D38 {
    var txt = Txt{ .s = s, .i = 0 };
    var ch = txt.nextChar();
    const sign = ch == a.ascii_minus;
    if ((ch == a.ascii_plus) or (ch == a.ascii_minus)) {
        ch = txt.nextChar();
    }
    const r = parseFiniteValueText(sign, ch, &txt, 38);
    if ((r.status == .SUCCESS) and (r.res == residue.RESIDUE_EXACT)) {
        return d38mod.d38_fromSignQExp_64x64(r.sign, r.qExp, r.coeff.dw0(), r.coeff.dw1());
    }
    impossible("D38 parse error");
}

// MARK: - D48 parse (exact <= 48-digit coefficient form)

/// Exact `[+-]digits[.digits][(e|E)[+-]digits]` with at most 48 significant
/// digits. D38's parser builds a U128 coefficient, which cannot hold 48 digits,
/// so D48 has its own: used for constants and tests only (D48 work order).
pub fn d48_parse(s: []const u8) D48 {
    var i: usize = 0;
    var sign = false;
    if ((i < s.len) and ((s[i] == a.ascii_plus) or (s[i] == a.ascii_minus))) {
        sign = s[i] == a.ascii_minus;
        i += 1;
    }
    var coeff: u160 = 0;
    var sigDigits: i64 = 0;
    var anyDigit = false;
    var fracDigits: i64 = 0;
    var hasDot = false;
    while (i < s.len) : (i += 1) {
        const ch = s[i];
        if ((ch >= a.ascii_0) and (ch <= a.ascii_9)) {
            anyDigit = true;
            if (hasDot) fracDigits += 1;
            if ((coeff != 0) or (ch != a.ascii_0)) sigDigits += 1;
            if (sigDigits > 48) impossible("D48 parse: more than 48 significant digits");
            coeff = coeff * 10 + (ch - a.ascii_0);
        } else if ((ch == a.ascii_dot) and !hasDot) {
            hasDot = true;
        } else {
            break;
        }
    }
    if (!anyDigit) impossible("D48 parse error");
    var exp: i64 = 0;
    if ((i < s.len) and ((s[i] == 'e') or (s[i] == 'E'))) {
        i += 1;
        var expSign = false;
        if ((i < s.len) and ((s[i] == a.ascii_plus) or (s[i] == a.ascii_minus))) {
            expSign = s[i] == a.ascii_minus;
            i += 1;
        }
        const start = i;
        while ((i < s.len) and (s[i] >= a.ascii_0) and (s[i] <= a.ascii_9)) : (i += 1) {
            exp = exp * 10 + (s[i] - a.ascii_0);
            if (exp > 1_000_000_000) impossible("D48 parse: exponent out of range");
        }
        if (i == start) impossible("D48 parse error");
        if (expSign) exp = -exp;
    }
    if (i != s.len) impossible("D48 parse error");
    if (coeff == 0) return d48mod.D48_ZERO; // the internal domain has no −0
    return d48mod.d48_fromSignQExp_160(sign, exp - fracDigits, .{ .v = coeff });
}

// MARK: - Tests

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

fn eq(dd: D128, sign: bool, qExp: i64, coeff: u128) bool {
    return (d.d128_isNegative(dd) == sign) and (d.d128_qExp(dd) == qExp) and (d.d128_u128(dd).v == coeff);
}

test "parse finite forms" {
    try expect(eq(d128_parseOrNaN("0"), false, 0, 0));
    try expect(eq(d128_parseOrNaN("123"), false, 0, 123));
    try expect(eq(d128_parseOrNaN("-45.6"), true, -1, 456));
    try expect(eq(d128_parseOrNaN("1.5e3"), false, 2, 15)); // 15 * 10^2
    try expect(eq(d128_parseOrNaN("1_000"), false, 0, 1000)); // separator
    try expect(eq(d128_parseOrNaN("0.001"), false, -3, 1));
    // 34-digit coefficient exactly.
    try expect(eq(d128_parseOrNaN("9999999999999999999999999999999999"), false, 0, std.math.pow(u128, 10, 34) - 1));
}

test "parse specials" {
    try expect(d.d128_isINF(d128_parseOrNaN("Infinity")) and !d.d128_isNegative(d128_parseOrNaN("Infinity")));
    try expect(d.d128_isINF(d128_parseOrNaN("-inf")) and d.d128_isNegative(d128_parseOrNaN("-inf")));
    try expect(d.d128_isQNAN(d128_parseOrNaN("NaN")));
    try expect(d.d128_isSNAN(d128_parseOrNaN("sNaN")));
    const nanp = d128_parseOrNaN("NaN123");
    try expect(d.d128_isQNAN(nanp) and d.d128_nanPayload(nanp).v == 123);
}

test "parse rounds beyond 34 digits" {
    // 35 significant digits → trimmed to 34 with a rounding residue.
    const r = d128_parseOrNaN("12345678901234567890123456789012345"); // 35 digits
    try expect(d.d128_digitLen(r) == 34 and d.d128_sciExp(r) == 34);
    // Exact-half tie, ties-to-even down: 105 (3 digits) parsed at 2-digit cap would
    // round, but here confirm a known 35-digit power case → 10^33 at qExp 1.
    const p = d128_parseOrNaN("10000000000000000000000000000000005"); // 10^34 + 5 (35 digits)
    try expect(eq(p, false, 1, std.math.pow(u128, 10, 33)));
}

test "parse failures yield NaN" {
    try expect(d.d128_isNAN(d128_parseOrNaN("")));
    try expect(d.d128_isNAN(d128_parseOrNaN("1.2.3")));
    try expect(d.d128_isNAN(d128_parseOrNaN("abc")));
    try expect(d.d128_isNAN(d128_parseOrNaN("1e")));
    var out: D128 = undefined;
    try expect(!d128_parse("xyz", &out));
    try expect(d128_parse("42", &out) and eq(out, false, 0, 42));
}

test "d38 parse exact" {
    const x = d38_parse("3.14");
    try expectEqual(@as(u128, 314), d38mod.d38_u128(x).v);
    try expectEqual(@as(i64, -2), d38mod.d38_qExp(x));
}

test "d48 parse exact" {
    const x = d48_parse("3.14");
    try expectEqual(@as(u192, 314), d48mod.d48_u160(x).v);
    try expectEqual(@as(i64, -2), d48mod.d48_qExp(x));
    const y = d48_parse("-0.000999999999999999999999999999999999999999999999999E+10");
    try expect(d48mod.d48_signFlag(y));
    try expectEqual(std.math.pow(u192, 10, 48) - 1, d48mod.d48_u160(y).v);
    try expectEqual(@as(i64, -51 + 10), d48mod.d48_qExp(y));
    try expect(d48mod.d48_isZero(d48_parse("-0.000")));
}

// MARK: - Tests: the parenthesised NaN payload
//
// NanParenPayloadWorkOrder.md §5. "NaN(123)" is an alternative spelling of
// "NaN123", positional and balanced: the '(' must follow the word immediately,
// at least one digit must appear, and the ')' must be the last character of the
// input. The two spellings are required to produce bit-identical values, so
// every acceptance case here asserts against its bare twin rather than against
// a second table of expected encodings -- the forms cannot drift apart.
//
// The reject set fails as FAILURE_PARSING_NAN, which the boundary API surfaces
// only as a false return; ParseStatus does not cross d128_parse.

const print = @import("d128_print.zig");

// Parenthesised spelling paired with the bare spelling it must equal.
const nanParenEquivalentPairs = [_][2][]const u8{
    .{ "NaN(123)", "NaN123" },
    .{ "sNaN(5)", "sNaN5" },
    .{ "-qNaN(7)", "-qNaN7" },
    .{ "nan(0)", "nan0" },
    .{ "NaN(0001)", "NaN0001" },
    .{ "-sNaN(45)", "-sNaN45" },
};

const nanParenRejects = [_][]const u8{
    "NaN()", // no digit inside the parentheses
    "NaN(", // unbalanced, no digit
    "NaN(1", // unbalanced
    "NaN(1]", // mismatched closer
    "NaN(1)2(3)", // the legacy base read this as payload 123; not this form
    "NaN(1)x", // ')' is not the last character
    "NaN)1(", // reversed
    "NaN (1)", // '(' does not follow the word immediately
    "NaN[1]", // square brackets are not this form
    "NaN{1}", // curly braces are not this form
    "NaN(abc)", // the payload alphabet is decimal digits, not strtod's
    "NaN(0x1c8)", // likewise
    "NaN(1_2)", // the underscore separator does not reach NaN payloads
};

// The spellings the restructured digit loop must not regress.
const nanParenBareStillAccepted = [_][]const u8{
    "NaN",    "nan",   "-NaN",  "qNaN",    "sNaN", "-sNaN",
    "NaN123", "qNaN7", "sNaN5", "-sNaN45", "NaN0",
};

test "nan paren payload: paren form equals bare form" {
    for (nanParenEquivalentPairs) |pair| {
        var paren: D128 = undefined;
        var bare: D128 = undefined;
        try expect(d128_parse(pair[0], &paren));
        try expect(d128_parse(pair[1], &bare));
        try expect(d.d128_bitwiseEQ(paren, bare));
    }
}

test "nan paren payload: rejects malformed spellings" {
    for (nanParenRejects) |input| {
        var out: D128 = undefined;
        try expect(!d128_parse(input, &out));
    }
}

test "nan paren payload: bare spellings still parse" {
    for (nanParenBareStillAccepted) |input| {
        var out: D128 = undefined;
        try expect(d128_parse(input, &out));
    }
}

// Rendering never emits parentheses -- a value parsed from the parenthesised
// form prints back in the bare form.
test "nan paren payload: renders bare" {
    const cases = [_][2][]const u8{
        .{ "NaN(123)", "NaN123" },
        .{ "-sNaN(45)", "-sNaN45" },
        .{ "NaN(0001)", "NaN1" },
        .{ "NaN(0)", "NaN" },
    };
    var buf: [64]u8 = undefined;
    for (cases) |c| {
        const n = print.d128_format(d128_parseOrNaN(c[0]), print.FORMAT_AUTO, &buf);
        try expect(std.mem.eql(u8, buf[0..@intCast(n)], c[1]));
    }
}

// The 33-digit limit counts digits AS WRITTEN, inside the parentheses exactly
// as it counts bare ones: 34 digits is non-canonical and reads as payload zero
// (IEEE 754-2019 §3.5.2).
test "nan paren payload: digit limit counts as written" {
    const nines33 = "9" ** 33;
    const nines34 = "9" ** 34;

    var paren33: D128 = undefined;
    var bare33: D128 = undefined;
    var paren34: D128 = undefined;
    try expect(d128_parse("NaN(" ++ nines33 ++ ")", &paren33));
    try expect(d128_parse("NaN" ++ nines33, &bare33));
    try expect(d128_parse("NaN(" ++ nines34 ++ ")", &paren34));

    try expect(d.d128_bitwiseEQ(paren33, bare33));
    try expect(d.d128_nanPayload(paren33).v != 0);
    try expect(d.d128_nanPayload(paren34).v == 0);
}
