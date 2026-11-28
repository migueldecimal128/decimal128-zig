//! Parse a decimal128 (and the exact 48-digit D48, d48_parse) from text. Accepts an
//! optional sign, a coefficient with an optional '.', an optional 'E'/'e' exponent, '_'
//! digit separators, Inf / Infinity, and NaN / qNaN / sNaN with an optional decimal
//! payload (words case-insensitive). `d128_parse_ctxnull` is the general body: on
//! syntactic failure it returns null and signals invalidOperation on a non-null context.
//! `d128_parseOrNaN` is best effort: a quiet NaN on failure, never null.
//!
//! Holder structs replace multiple return values: each packet fully describes its
//! layer's output, so callers never carry loose locals alongside the status.
//!
//! In Zig: a byte cursor over a slice; reads past the end return 0. Accumulators are
//! u64 (a 19-digit chunk fits u64 exactly), so there is no signed-overflow concern.

const std = @import("std");
const a = @import("d128_constants.zig");
const d = @import("d128.zig");
const D128 = d.D128;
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
const Flags = @import("flags.zig").Flags;
const round05Up = @import("round05_up.zig");

inline fn imax(x: i64, y: i64) i64 {
    return if (x > y) x else y;
}

const D128ParseResult = struct {
    status: ParseStatus,
    value: D128,

    fn success(value: D128) D128ParseResult {
        return .{ .status = .SUCCESS, .value = value };
    }

    fn failure(status: ParseStatus) D128ParseResult {
        return .{ .status = status, .value = d.D128_QNAN0 };
    }
};

const FiniteParseResult = struct {
    status: ParseStatus,
    sign: bool,
    qExp: i64,
    coeff: U128,
    res: Residue,

    fn failure(status: ParseStatus) FiniteParseResult {
        return .{ .status = status, .sign = false, .qExp = 0, .coeff = U128{ .v = 0 }, .res = residue.RESIDUE_EXACT };
    }
};

// MARK: - Boundary API

/// Parse a `D128`, observing parse flags on `ctx` when non-nil. `ctx == nil`
/// means a quiet parse. Returns `nil` on syntactic failure.
pub fn d128_parse_ctxnull(s: []const u8, ctxnull: ?*Context, out: *D128) bool {
    var txt = Txt{ .s = s, .i = 0 };
    const r = parseDec34_ctxnull(&txt, ctxnull);
    if (r.status == .SUCCESS) {
        out.* = r.value;
        return true;
    }
    verify(d.d128_isNAN(r.value), "");
    _ = ctx_mod.ctxSignalInvalidOperation_ctxnull(ctxnull, .PARSE_MALFORMED, d.D128_QNAN0);
    return false;
}

/// Parse a `D128` using the default decimal128 context (tiesToEven, no flag
/// sink). Returns `nil` on syntactic failure.
pub fn d128_parse(s: []const u8, out: *D128) bool {
    return d128_parse_ctxnull(s, null, out);
}

/// Parse a `D128`, observing flags raised during parsing on `ctx`.
pub fn d128_parse_ctx(s: []const u8, ctx: *Context, out: *D128) bool {
    return d128_parse_ctxnull(s, ctx, out);
}

/// Parse, or return a quiet NaN on failure ("best effort", never `nil`).
pub fn d128_parseOrNaN(s: []const u8) D128 {
    var out: D128 = undefined;
    if (d128_parse(s, &out)) {
        return out;
    }
    return d.D128_QNAN0;
}

// MARK: - D48 parse (exact <= 48-digit coefficient form)

/// Parse a `D48` exactly: an optional sign, digits with at most one '.', an
/// optional exponent; at most 48 significant digits. Traps on malformed or
/// inexact input. A zero parses to D48_ZERO (no -0).
pub fn d48_parse(s: []const u8) D48 {
    // The D128 parser builds a U128 coefficient, which cannot hold 48 digits, so D48
    // has its own: used for constants and tests only.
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
            if (hasDot) {
                fracDigits += 1;
            }
            if ((coeff != 0) or (ch != a.ascii_0)) {
                sigDigits += 1;
            }
            if (sigDigits > 48) {
                impossible("D48 parse: more than 48 significant digits");
            }
            coeff = coeff * 10 + (ch - a.ascii_0);
        } else if ((ch == a.ascii_dot) and !hasDot) {
            hasDot = true;
        } else {
            break;
        }
    }
    if (!anyDigit) {
        impossible("D48 parse error");
    }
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
            if (exp > 1_000_000_000) {
                impossible("D48 parse: exponent out of range");
            }
        }
        if (i == start) {
            impossible("D48 parse error");
        }
        if (expSign) {
            exp = -exp;
        }
    }
    if (i != s.len) {
        impossible("D48 parse error");
    }
    if (coeff == 0) {
        return d48mod.D48_ZERO; // the internal domain has no −0
    }
    return d48mod.d48_fromSignQExp_160(sign, exp - fracDigits, .{ .v = coeff });
}

// MARK: - Byte cursor (reads past the end return 0)

const Txt = struct {
    s: []const u8,
    i: usize,

    fn nextChar(self: *Txt) u8 {
        if (self.i >= self.s.len) {
            return 0;
        }
        const c = self.s[self.i];
        self.i += 1;
        return c;
    }
    fn nextCharLowercase(self: *Txt) u8 {
        if (self.i >= self.s.len) {
            return 0;
        }
        const c = self.s[self.i];
        self.i += 1;
        return c | 0x20;
    }
};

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
            if (rounding.code == Round.ROUND_05_UP.code) {
                // Cold route: toward zero, then fix the last digit (round05_up.zig).
                var local = Flags.new();
                var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
                const t = finalize.finalize_128_ctxnull(r.sign, r.qExp, r.coeff, r.res, Round.ROUND_TOWARD_ZERO, &tz);
                return D128ParseResult.success(round05Up.round05Up_finish_ctxnull(t, &local, ctxnull));
            }
            const value = finalize.finalize_128_ctxnull(r.sign, r.qExp, r.coeff, r.res, rounding, ctxnull);
            return D128ParseResult.success(value);
        }
        return D128ParseResult.failure(r.status);
    }
    const chLower = ch | 0x20;
    if (chLower == a.ascii_i) {
        return parseInfinityText(sign, ch, txt);
    }
    if ((chLower == a.ascii_n) or (chLower == a.ascii_s) or (chLower == a.ascii_q)) {
        return parseNanText(sign, ch, txt);
    }
    if (chFirst == 0) {
        return D128ParseResult.failure(.EMPTY_STRING);
    }
    return D128ParseResult.failure(.INVALID_FORMAT);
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
                return D128ParseResult.failure(.FAILURE_PARSING_INFINITY);
            }
        }
        chPrev = ch;
        ch = txt.nextCharLowercase();
        i += 1;
    }
    if ((ch != 0) or ((chPrev != a.ascii_f) and (chPrev != a.ascii_y))) {
        return D128ParseResult.failure(.FAILURE_PARSING_INFINITY);
    }
    return D128ParseResult.success(d.d128_infinity(sign));
}

// Parse `NaN`, `qNaN` or `sNaN` (case-insensitive) with an optional decimal
// payload. The payload may be written bare (`NaN123`) or parenthesised
// (`NaN(123)`); the two spellings produce bit-identical values.
//
// The parenthesised form is positional and balanced: the `(` must follow the
// word immediately, at least one digit must appear, and the `)` must be the
// last character of the input. So `NaN()`, `NaN(1`, `NaN(1]`, `NaN(1)2(3)`
// and `NaN (1)` are all rejected, and `NaN[1]` / `NaN{1}` are not this form
// at all. The payload alphabet stays decimal digits -- this is a
// paren-tolerant spelling of our own payload syntax, not C `strtod`'s
// `NAN(n-char-sequence)`, which reads letters and underscores too.
//
// Rendering never emits parentheses: `NaN(123)` prints back as `NaN123`.
fn parseNanText(sign: bool, chFirst: u8, txt: *Txt) D128ParseResult {
    var ch = chFirst | 0x20;
    const hasS = ch == a.ascii_s;
    const hasQ = ch == a.ascii_q;
    if (hasS or hasQ) {
        ch = txt.nextCharLowercase();
    }
    if ((ch != a.ascii_n) or (txt.nextCharLowercase() != a.ascii_a) or (txt.nextCharLowercase() != a.ascii_n)) {
        return D128ParseResult.failure(.FAILURE_PARSING_NAN);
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
            return D128ParseResult.failure(.FAILURE_PARSING_NAN);
        }
    } else if (ch != 0) {
        // unchanged: a bare payload runs to end of input
        return D128ParseResult.failure(.FAILURE_PARSING_NAN);
    }
    var payload: U128 = undefined;
    if (first19accumulator == 0) {
        payload = U128{ .v = accumulator };
    } else {
        payload = mulPow10_128_128(@bitCast(first19accumulator), 0, remainingDigitCount);
        payload = arith.add_128_128x128(payload.dw0(), payload.dw1(), @bitCast(accumulator), 0);
    }
    return D128ParseResult.success(d.d128_nan_64x64(sign, hasS, payload.dw0(), payload.dw1()));
}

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
            if (hasDot) {
                return FiniteParseResult.failure(.DOUBLE_DOT);
            }
            if (chPrev == a.ascii_underbar) {
                return FiniteParseResult.failure(.INVALID_UNDERSCORE_LOCATION);
            }
            hasDot = true;
        } else if (ch == a.ascii_underbar) {
            if ((chPrev < a.ascii_0) or (chPrev > a.ascii_9)) {
                return FiniteParseResult.failure(.INVALID_UNDERSCORE_LOCATION);
            }
        } else {
            impossible("cannot be here");
        }
        chPrev = ch;
        ch = txt.nextChar();
    }
    if (!hasCoefficientDigit) {
        return FiniteParseResult.failure(.NO_COEFFICIENT_DIGIT);
    }
    if (chPrev == a.ascii_underbar) {
        return FiniteParseResult.failure(.INVALID_UNDERSCORE_LOCATION);
    }
    if ((ch | 0x20) == a.ascii_e) {
        if (chPrev == a.ascii_underbar) {
            return FiniteParseResult.failure(.INVALID_UNDERSCORE_LOCATION);
        }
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
                    return FiniteParseResult.failure(.INVALID_UNDERSCORE_LOCATION);
                }
            }
            chPrev = ch;
            ch = txt.nextChar();
        }
        if (chPrev == a.ascii_underbar) {
            return FiniteParseResult.failure(.INVALID_UNDERSCORE_LOCATION);
        }
        if (!hasExpDigit) {
            return FiniteParseResult.failure(.NO_EXPONENT_DIGIT);
        }
        if (expSignificantDigitCount > 4) {
            exp = 9999;
        }
    }
    if (ch != 0) {
        return FiniteParseResult.failure(.UNEXPECTED_CHAR);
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
