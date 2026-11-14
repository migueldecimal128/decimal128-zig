//! decimal128 → string in four GDAS styles (auto / exponential / engineering /
//! coefficient·qExp). Renders into a 64-byte scratch buffer, then copies to the
//! caller's NUL-terminated output.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ac = @import("d128_constants.zig");
const ipp = @import("integer_parse_print.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const arith = @import("../primitive/u128_arith.zig");
const U128 = @import("../primitive/u128.zig").U128;
const verify = @import("../verify.zig").verify;

pub const FORMAT_AUTO: i64 = 0;
pub const FORMAT_EXPONENTIAL: i64 = 1;
pub const FORMAT_ENGINEERING: i64 = 2;
pub const FORMAT_COEFFICIENT_QEXP: i64 = 3;

const MIN_PLAIN_EXPONENT: i64 = -6;
const SMALL_INTEGER_MAXX: i64 = 16;
const SMALL_INTEGER_BCE: i64 = 31;

const SPECIAL_VALUE_STRINGS = [_][]const u8{
    "Infinity", "-Infinity", "NaN", "-NaN", "sNaN", "-sNaN",
};

const SMALL_INTEGER_STRINGS = [_][]const u8{
    "0",  "1",  "2",  "3",  "4",  "5",  "6",  "7",  "8",  "9",  "10",  "11",  "12",  "13",  "14",  "15",
    "-0", "-1", "-2", "-3", "-4", "-5", "-6", "-7", "-8", "-9", "-10", "-11", "-12", "-13", "-14", "-15",
};

inline fn imax(a: i64, b: i64) i64 {
    return if (a > b) a else b;
}
inline fn imin(a: i64, b: i64) i64 {
    return if (a < b) a else b;
}

// eExp adjustment: -(digitLen != 0).
inline fn adjExp(digitLen: i64) i64 {
    return (-digitLen) >> 63;
}

fn copyLiteral(ascii: []u8, s: []const u8) i64 {
    var n: usize = 0;
    while (n < s.len) : (n += 1) {
        ascii[n] = s[n];
    }
    return @intCast(s.len);
}

/// Render x in the given style into out (NUL-terminated; out must hold >= 64
/// bytes). Returns the string length.
pub fn d128_format(x: D128, formatStyle: i64, out: []u8) i64 {
    return d128ToString(x, formatStyle, out);
}

noinline fn d128ToString(x: D128, formatStyle: i64, out: []u8) i64 {
    var ascii: [64]u8 = undefined;
    ascii[0] = ac.ascii_minus;
    var len: i64 = undefined;
    if (d.d128_isFIN(x)) {
        len = toFiniteString(d.d128_signFlag(x), d.d128_qExp(x), d.d128_u128(x), formatStyle, &ascii);
    } else {
        len = toNonFiniteString(x, &ascii);
    }
    var i: usize = 0;
    while (i < @as(usize, @intCast(len))) : (i += 1) {
        out[i] = ascii[i];
    }
    out[@intCast(len)] = 0;
    return len;
}

fn toNonFiniteString(x: D128, ascii: []u8) i64 {
    const signBit = d.d128_signBit(x);
    if (d.d128_isINF(x)) {
        return copyLiteral(ascii, SPECIAL_VALUE_STRINGS[@intCast(signBit)]);
    }
    const snanBit: i64 = if (d.d128_isNotSNAN(x)) 0 else 1;
    const nanIndex = 2 + (snanBit << 1);
    const nanStr = SPECIAL_VALUE_STRINGS[@intCast(nanIndex + signBit)];
    const nanPayload = d.d128_nanPayload(x);
    if (arith.isZero_bool_128(nanPayload.dw0(), nanPayload.dw1())) {
        return copyLiteral(ascii, nanStr);
    }
    var i = signBit;
    if (snanBit == 1) {
        ascii[@intCast(i)] = ac.ascii_s;
        i += 1;
    }
    ascii[@intCast(i)] = ac.ascii_N;
    i += 1;
    ascii[@intCast(i)] = ac.ascii_a;
    i += 1;
    ascii[@intCast(i)] = ac.ascii_N;
    i += 1;
    const digitLen = calc.digitLen_int_128(nanPayload.dw0(), nanPayload.dw1());
    const totalLen = i + digitLen;
    ipp.u128ToASCII(digitLen, nanPayload, ascii, i);
    return totalLen;
}

fn toFiniteString(sign: bool, qExp: i64, u128v: U128, formatStyle: i64, ascii: []u8) i64 {
    const digitLen = calc.digitLen_int_128(u128v.dw0(), u128v.dw1());
    const eExp = qExp + digitLen + adjExp(digitLen);
    if (formatStyle == FORMAT_COEFFICIENT_QEXP) {
        return toCoefficientQExpString(sign, qExp, u128v, digitLen, ascii);
    }
    if (formatStyle != FORMAT_EXPONENTIAL) {
        if (qExp == 0) {
            return toIntegerString(sign, u128v, ascii);
        }
        if ((qExp < 0) and (eExp >= MIN_PLAIN_EXPONENT)) {
            return toDecimalPointString(sign, qExp, u128v, digitLen, ascii);
        }
        if (formatStyle == FORMAT_ENGINEERING) {
            return toEngineeringString(sign, eExp, u128v, digitLen, ascii);
        }
    }
    return toExponentialString(sign, eExp, u128v, digitLen, ascii);
}

fn toIntegerString(sign: bool, u128v: U128, ascii: []u8) i64 {
    const signBit: i64 = if (sign) 1 else 0;
    if (arith.cmp_int_128x128(u128v.dw0(), u128v.dw1(), SMALL_INTEGER_MAXX, 0) < 0) {
        const raw = (signBit << 4) + u128v.dw0();
        const i = raw & SMALL_INTEGER_BCE;
        return copyLiteral(ascii, SMALL_INTEGER_STRINGS[@intCast(i)]);
    }
    verify(ascii[0] == ac.ascii_minus, "");
    const digitLen = calc.digitLen_int_128(u128v.dw0(), u128v.dw1());
    ipp.u128ToASCII(digitLen, u128v, ascii, signBit);
    return signBit + digitLen;
}

fn toDecimalPointString(sign: bool, qExp: i64, u128v: U128, digitLen: i64, ascii: []u8) i64 {
    const digitsRightOfDecimal = -qExp;
    const leadingZeroCount = imax(1 + digitsRightOfDecimal - digitLen, 0);
    const signLen: i64 = if (sign) 1 else 0;
    const totalLen = signLen + leadingZeroCount + 1 + digitLen;
    verify(ascii[0] == ac.ascii_minus, "");

    if (leadingZeroCount > 0) {
        ascii[@intCast(signLen)] = ac.ascii_0;
        ascii[@intCast(signLen + 1)] = ac.ascii_dot;
        var idx = signLen + 2;
        while (idx < signLen + leadingZeroCount + 1) : (idx += 1) {
            ascii[@intCast(idx)] = ac.ascii_0;
        }
        ipp.u128ToASCII(digitLen, u128v, ascii, signLen + leadingZeroCount + 1);
        return totalLen;
    }

    ipp.u128ToASCII(digitLen, u128v, ascii, signLen);
    const iDot = totalLen - digitsRightOfDecimal - 1;
    var i = totalLen - 1;
    while (i > iDot) : (i -= 1) {
        ascii[@intCast(i)] = ascii[@intCast(i - 1)];
    }
    ascii[@intCast(iDot)] = ac.ascii_dot;
    return totalLen;
}

fn toExponentialString(sign: bool, eExp: i64, u128v: U128, digitLen: i64, ascii: []u8) i64 {
    const eExpMask = eExp >> 63;
    const eExpAbs = (eExp ^ eExpMask) - eExpMask;
    const signLen: i64 = if (sign) 1 else 0;
    const decimalPointLen: i64 = if (digitLen > 1) 1 else 0;
    const printedDigitLen = digitLen + 1 + adjExp(digitLen);
    const expSignByte: u8 = if (eExp < 0) ac.ascii_minus else ac.ascii_plus;
    const expDigitLen = imax(calc.digitLen_int_32(eExpAbs), 1);
    const totalLen = signLen + decimalPointLen + printedDigitLen + 1 + 1 + expDigitLen;
    verify(ascii[0] == ac.ascii_minus, "");
    ipp.u128ToASCII(printedDigitLen, u128v, ascii, signLen + decimalPointLen);
    if (decimalPointLen > 0) {
        ascii[@intCast(signLen)] = ascii[@intCast(signLen + 1)];
        ascii[@intCast(signLen + 1)] = ac.ascii_dot;
    }
    const iE = signLen + decimalPointLen + printedDigitLen;
    ascii[@intCast(iE)] = ac.ascii_E;
    ascii[@intCast(iE + 1)] = expSignByte;
    ipp.renderTailDigitsBeforeIndex(expDigitLen, eExpAbs, ascii, totalLen);
    return totalLen;
}

fn toEngineeringString(sign: bool, eExp: i64, u128v: U128, digitLen: i64, ascii: []u8) i64 {
    const signLen: i64 = if (sign) 1 else 0;
    const isZero = digitLen == 0;
    var zerExpAdjustment: i64 = 0;
    var fnzExpAdjustment: i64 = 0;
    if (isZero) {
        zerExpAdjustment = @mod(3 - @mod(@mod(eExp, 3) + 3, 3), 3);
    } else {
        fnzExpAdjustment = @mod(if (eExp >= 0) eExp else (@mod(eExp, 3) + 3), 3);
    }
    const adjustedExp = eExp + zerExpAdjustment - fnzExpAdjustment;
    const adjustedExpMask = adjustedExp >> 63;
    const adjustedExpAbs = (adjustedExp ^ adjustedExpMask) - adjustedExpMask;
    const expSign: u8 = if (adjustedExp < 0) ac.ascii_minus else ac.ascii_plus;
    const expDigitLen = imax(calc.digitLen_int_32(adjustedExpAbs), 1);
    var i: i64 = undefined;
    if (isZero) {
        ascii[@intCast(signLen + 0)] = ac.ascii_0;
        if (zerExpAdjustment > 0) {
            ascii[@intCast(signLen + 1)] = ac.ascii_dot;
            ascii[@intCast(signLen + 2)] = ac.ascii_0;
            if (zerExpAdjustment > 1) {
                ascii[@intCast(signLen + 3)] = ac.ascii_0;
            }
        }
        i = signLen + 1 + (if (zerExpAdjustment == 0) @as(i64, 0) else 1 + zerExpAdjustment);
    } else {
        const expAlignZeroCount = imin(imax(0, 1 + fnzExpAdjustment - digitLen), 2);
        const leftOfRadixPointCount = 1 + fnzExpAdjustment;
        const decimalPointLen: i64 = if (digitLen > leftOfRadixPointCount) 1 else 0;

        ipp.u128ToASCII(digitLen, u128v, ascii, signLen + decimalPointLen);
        i = signLen + decimalPointLen + digitLen;

        if (expAlignZeroCount >= 1) {
            if (expAlignZeroCount > 1) {
                ascii[@intCast(i)] = ac.ascii_0;
                i += 1;
            }
            ascii[@intCast(i)] = ac.ascii_0;
            i += 1;
        } else if (digitLen > leftOfRadixPointCount) {
            var j: i64 = 0;
            while (j < leftOfRadixPointCount) : (j += 1) {
                ascii[@intCast(signLen + j)] = ascii[@intCast(signLen + j + 1)];
            }
            ascii[@intCast(signLen + leftOfRadixPointCount)] = ac.ascii_dot;
        }
    }
    if (adjustedExp == 0) {
        return i;
    }
    ascii[@intCast(i)] = ac.ascii_E;
    i += 1;
    ascii[@intCast(i)] = expSign;
    i += 1;
    ipp.uIntToASCII(expDigitLen, adjustedExpAbs, ascii, i);
    return i + expDigitLen;
}

fn toCoefficientQExpString(sign: bool, qExp: i64, u128v: U128, digitLen: i64, ascii: []u8) i64 {
    const signLen: i64 = if (sign) 1 else 0;
    const qExpAbs = if (qExp < 0) -qExp else qExp;
    const printedDigitLen = imax(digitLen, 1);
    const expSignByte: u8 = if (qExp < 0) ac.ascii_minus else ac.ascii_plus;
    const expDigitLen = imax(calc.digitLen_int_32(qExpAbs), 1);
    const totalLen = signLen + printedDigitLen + 1 + 1 + expDigitLen;
    verify(ascii[0] == ac.ascii_minus, "");
    var i = signLen;
    ipp.u128ToASCII(printedDigitLen, u128v, ascii, signLen);
    i += printedDigitLen;
    ascii[@intCast(i)] = ac.ascii_E;
    i += 1;
    ascii[@intCast(i)] = expSignByte;
    i += 1;
    ipp.u64ToASCII(expDigitLen, qExpAbs, ascii, i);
    i += expDigitLen;
    verify(i == totalLen, "");
    return totalLen;
}

// MARK: - Tests

const parse = @import("d128_parse.zig");
const expectEqualStrings = std.testing.expectEqualStrings;

fn fmtAuto(x: D128, buf: []u8) []const u8 {
    const n = d128_format(x, FORMAT_AUTO, buf);
    return buf[0..@intCast(n)];
}

test "print integer / decimal / scientific styles" {
    var buf: [64]u8 = undefined;
    try expectEqualStrings("0", fmtAuto(d.d128_zero(false, 0), &buf));
    try expectEqualStrings("123", fmtAuto(d.decimalFNZ_64x64(false, 0, 123, 0), &buf));
    try expectEqualStrings("-7", fmtAuto(d.decimalFNZ_64x64(true, 0, 7, 0), &buf));
    try expectEqualStrings("1.5", fmtAuto(d.decimalFNZ_64x64(false, -1, 15, 0), &buf));
    try expectEqualStrings("0.001", fmtAuto(d.decimalFNZ_64x64(false, -3, 1, 0), &buf));
    // large exponent → scientific.
    try expectEqualStrings("1.5E+7", fmtAuto(d.decimalFNZ_64x64(false, 6, 15, 0), &buf));
}

test "print specials" {
    var buf: [64]u8 = undefined;
    try expectEqualStrings("Infinity", fmtAuto(d.D128_POS_INFINITY, &buf));
    try expectEqualStrings("-Infinity", fmtAuto(d.D128_NEG_INFINITY, &buf));
    try expectEqualStrings("NaN", fmtAuto(d.D128_QNAN0, &buf));
    try expectEqualStrings("sNaN", fmtAuto(d.D128_SNAN0, &buf));
    try expectEqualStrings("NaN123", fmtAuto(d.d128_nan_64x64(false, false, 123, 0), &buf));
}

test "parse then print round-trips (GDAS to-scientific)" {
    var buf: [64]u8 = undefined;
    const cases = [_][]const u8{ "0", "123", "-45.6", "0.001", "1.5E+7", "9.999999999999999999999999999999999E+6144", "Infinity", "NaN" };
    for (cases) |c| {
        const v = parse.d128_parseOrNaN(c);
        try expectEqualStrings(c, fmtAuto(v, &buf));
    }
}

test "coefficient-qExp and engineering styles" {
    var buf: [64]u8 = undefined;
    // 15 at qExp -1 → "15E-1" in raw cohort form.
    try expectEqualStrings("15E-1", buf[0..@intCast(d128_format(d.decimalFNZ_64x64(false, -1, 15, 0), FORMAT_COEFFICIENT_QEXP, &buf))]);
    // engineering: 1.5e7 → "15E+6".
    try expectEqualStrings("15E+6", buf[0..@intCast(d128_format(d.decimalFNZ_64x64(false, 6, 15, 0), FORMAT_ENGINEERING, &buf))]);
}
