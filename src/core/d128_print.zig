//! decimal128 to-string formatting. `d128_format` is the boundary entry. Its style codes
//! are the canonical package-boundary values, consistent with the Int-only Core
//! boundary: FORMAT_AUTO, the GDAS to-scientific form (plain when the exponent is <= 0
//! and the adjusted exponent is >= -6, scientific otherwise); FORMAT_EXPONENTIAL;
//! FORMAT_ENGINEERING; FORMAT_COEFFICIENT_QEXP, the raw coefficient and qExp; and
//! FORMAT_INTEL_LIBBID, the text of Intel libbid's bid128_to_string.
//!
//! In Zig: renders into a 64-byte scratch buffer, then copies to the caller's
//! NUL-terminated output.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const ac = @import("d128_constants.zig");
const ipp = @import("integer_parse_print.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const arith = @import("../primitive/u128_arith.zig");
const U128 = @import("../primitive/u128.zig").U128;
const verify = @import("../verify.zig").verify;
const umulHi_64_64x64 = @import("../primitive/tier0.zig").umulHi_64_64x64;

pub const FORMAT_AUTO: i64 = 0;
pub const FORMAT_EXPONENTIAL: i64 = 1;
pub const FORMAT_ENGINEERING: i64 = 2;
pub const FORMAT_COEFFICIENT_QEXP: i64 = 3;
/// bid128_to_string's text: +123E-2, +Inf, +NaN, +SNaN.
pub const FORMAT_INTEL_LIBBID: i64 = 4;

const MIN_PLAIN_EXPONENT: i64 = -6;
const SMALL_INTEGER_MAXX: i64 = 16;
const SMALL_INTEGER_BCE: i64 = 31;

const SPECIAL_VALUE_STRINGS = [_][]const u8{
    "Infinity", "-Infinity", "NaN", "-NaN", "sNaN", "-sNaN",
};

// FORMAT_INTEL_LIBBID's non-finite values: a sign always, and no payload.
const INTEL_LIBBID_SPECIAL_STRINGS = [_][]const u8{
    "+Inf", "-Inf", "+NaN", "-NaN", "+SNaN", "-SNaN",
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

fn copyLiteral(ascii: []u8, s: []const u8) i64 {
    var n: usize = 0;
    while (n < s.len) : (n += 1) {
        ascii[n] = s[n];
    }
    return @intCast(s.len);
}

// MARK: - 64-bit coefficient fast path
//
// Plain output (an integer, or digits with a decimal point and no exponent) of a finite
// value whose coefficient fits in 64 bits (at most 20 digits) is written straight into
// `out` with 8-byte word stores. The coefficient becomes up to three 8-digit lanes held
// in registers: l0 (top, at most 4 digits), l1, l2 (low 8 digits), read as a
// 24-character, zero-padded digit string. A lane is one 64-bit word whose bytes are
// ASCII digits, first digit in the low byte. Any 8-character window of the digit
// string is a funnel shift across two lanes, so nothing is read back from memory. Each
// store may write up to 7 bytes past the characters it owns; the next store or the NUL
// overwrites them. The furthest byte written is out[31], inside the 64-byte `out`
// contract. Everything else goes to d128ToString.

const LANE_DIGIT_ZEROS: u64 = 0x3030303030303030;
const LANE_ZERO_POINT_ZEROS: u64 = 0x3030303030302E30; // "0.000000"
const M_U64_DIV_1E4_LANE: u64 = 0x346DC5D63886594B;
const M_U64_DIV_1E8_LANE: u64 = 0xABCC77118461CEFD;
const LANE_1E8: u64 = 100000000;

const Lanes64 = struct {
    l0: u64,
    l1: u64,
    l2: u64,
};

inline fn mulHiLane(a: u64, b: u64) u64 {
    return @bitCast(umulHi_64_64x64(@bitCast(a), @bitCast(b)));
}

/// Writes the 8 bytes of `lane` to out[at..at+8], low byte first, on any host byte order.
inline fn storeLane(out: []u8, at: i64, lane: u64) void {
    const i: usize = @intCast(at);
    std.mem.writeInt(u64, out[i..][0..8], lane, .little);
}

/// v < 1e8 -> its 8 decimal digits as one lane. Splits by 1e4 (multiply-high), then
/// divides every packed group by 100 and by 10 at once (multiply-shift-mask).
inline fn render8Lane(v: u64) u64 {
    const hi = mulHiLane(v, M_U64_DIV_1E4_LANE) >> 11;
    var x = hi | ((v - hi * 10000) << 32);
    const y = ((x *% 10486) >> 20) & 0x0000007F0000007F;
    x = y | ((x -% y *% 100) << 16);
    const z = ((x *% 103) >> 10) & 0x000F000F000F000F;
    return (z | ((x -% z *% 10) << 8)) | LANE_DIGIT_ZEROS;
}

/// Builds only the lanes `u` needs: one below 1e8, two below 1e16, else three.
inline fn u64ToLanes(u: u64) Lanes64 {
    var r = Lanes64{ .l0 = 0, .l1 = 0, .l2 = 0 };
    if (u < LANE_1E8) {
        r.l2 = render8Lane(u);
    } else if (u < LANE_1E8 * LANE_1E8) {
        const q1 = mulHiLane(u, M_U64_DIV_1E8_LANE) >> 26;
        r.l2 = render8Lane(u - q1 * LANE_1E8);
        r.l1 = render8Lane(q1);
    } else {
        const q1 = mulHiLane(u, M_U64_DIV_1E8_LANE) >> 26;
        r.l2 = render8Lane(u - q1 * LANE_1E8);
        const q2 = mulHiLane(q1, M_U64_DIV_1E8_LANE) >> 26;
        r.l1 = render8Lane(q1 - q2 * LANE_1E8);
        r.l0 = render8Lane(q2);
    }
    return r;
}

/// The 8 characters starting at position p (0..23) of the 24-character digit string.
inline fn laneWindow(lanes: Lanes64, p: i64) u64 {
    const k = p >> 3;
    const r: u6 = @intCast((p & 7) << 3);
    const a = if (k == 0) lanes.l0 else (if (k == 1) lanes.l1 else lanes.l2);
    const b = if (k == 0) lanes.l1 else (if (k == 1) lanes.l2 else @as(u64, 0));
    return (a >> r) | ((b << (56 - r)) << 8);
}

/// Integer output of coefficient u (sign length s): writes out and the NUL, returns the length.
fn toIntegerString64(s: i64, u: u64, out: []u8) i64 {
    var n = calc.digitLen_int_128(@bitCast(u), 0);
    if (n == 0) {
        n = 1;
    }
    const lanes = u64ToLanes(u);
    const p = 24 - n;
    var j: i64 = 0;
    while (j < n) : (j += 8) {
        storeLane(out, s + j, laneWindow(lanes, p + j));
    }
    out[@intCast(s + n)] = 0;
    return s + n;
}

/// Decimal-point output of an n-digit coefficient u with f digits after the point
/// (f - n <= 5; f <= 6 when n is 0): writes out and the NUL, returns the length.
fn toDecimalPointString64(s: i64, u: u64, n: i64, f: i64, out: []u8) i64 {
    const lanes = u64ToLanes(u);
    const p = 24 - n;
    if (n > f) {
        const ip = n - f;
        var j: i64 = 0;
        while (j < ip) : (j += 8) {
            storeLane(out, s + j, laneWindow(lanes, p + j));
        }
        out[@intCast(s + ip)] = ac.ascii_dot;
        const at = s + ip + 1;
        j = 0;
        while (j < f) : (j += 8) {
            storeLane(out, at + j, laneWindow(lanes, p + ip + j));
        }
        out[@intCast(s + n + 1)] = 0;
        return s + n + 1;
    }
    // "0." then f - n zeros, then the n digits: one prefix word, digits stored over its tail.
    storeLane(out, s, LANE_ZERO_POINT_ZEROS);
    const at = s + 2 + (f - n);
    var j: i64 = 0;
    while (j < n) : (j += 8) {
        storeLane(out, at + j, laneWindow(lanes, p + j));
    }
    out[@intCast(s + 2 + f)] = 0;
    return s + 2 + f;
}

/// Renders `x` as text in `formatStyle`, one of the `FORMAT_*` styles. Writes into
/// `out` (NUL-terminated; `out` must hold >= 64 bytes) and returns the string
/// length.
pub fn d128_format(x: D128, formatStyle: i64, out: []u8) i64 {
    if (((formatStyle == FORMAT_AUTO) or (formatStyle == FORMAT_ENGINEERING)) and d.d128_isFIN(x)) {
        const c = d.d128_u128(x);
        if (c.dw1() == 0) {
            const s: i64 = if (d.d128_signFlag(x)) 1 else 0;
            out[0] = ac.ascii_minus;
            const qExp = d.d128_qExp(x);
            if (qExp == 0) {
                return toIntegerString64(s, @bitCast(c.dw0()), out);
            }
            const n = calc.digitLen_int_128(c.dw0(), 0);
            const eExp = qExp + (if (n == 0) 0 else n - 1);
            if ((qExp < 0) and (eExp >= MIN_PLAIN_EXPONENT)) {
                return toDecimalPointString64(s, @bitCast(c.dw0()), n, -qExp, out);
            }
        }
    }
    return d128ToString(x, formatStyle, out);
}

noinline fn d128ToString(x: D128, formatStyle: i64, out: []u8) i64 {
    var ascii: [64]u8 = undefined;
    ascii[0] = ac.ascii_minus;
    var len: i64 = undefined;
    if (d.d128_isFIN(x)) {
        len = toFiniteString(d.d128_signFlag(x), d.d128_qExp(x), d.d128_u128(x), formatStyle, &ascii);
    } else if (formatStyle == FORMAT_INTEL_LIBBID) {
        len = toIntelLibbidNonFinite(x, &ascii);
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

    const nanPrefLen: i64 = if (snanBit == 1) 4 else 3;
    const prefLen = signBit + nanPrefLen;
    const digitLen = calc.digitLen_int_128(nanPayload.dw0(), nanPayload.dw1());
    const totalLen = prefLen + digitLen;

    if (signBit == 1) {
        ascii[0] = ac.ascii_minus;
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

    ipp.u128ToASCII(digitLen, nanPayload, ascii, i);
    return totalLen;
}

fn toFiniteString(sign: bool, qExp: i64, u128v: U128, formatStyle: i64, ascii: []u8) i64 {
    const digitLen = calc.digitLen_int_128(u128v.dw0(), u128v.dw1());
    const eExp = qExp + (if (digitLen == 0) 0 else digitLen - 1);
    if (formatStyle == FORMAT_COEFFICIENT_QEXP) {
        return toCoefficientQExpString(sign, qExp, u128v, digitLen, ascii);
    }
    if (formatStyle == FORMAT_INTEL_LIBBID) {
        return toIntelLibbidString(sign, qExp, u128v, digitLen, ascii);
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
    const digitLen = calc.digitLen_int_128(u128v.dw0(), u128v.dw1());
    if (sign) {
        ascii[0] = ac.ascii_minus;
    }
    ipp.u128ToASCII(digitLen, u128v, ascii, signBit);
    return signBit + digitLen;
}

fn toDecimalPointString(sign: bool, qExp: i64, u128v: U128, digitLen: i64, ascii: []u8) i64 {
    const digitsRightOfDecimal = -qExp;
    const leadingZeroCount = imax(1 + digitsRightOfDecimal - digitLen, 0);
    const signLen: i64 = if (sign) 1 else 0;
    const totalLen = signLen + leadingZeroCount + 1 + digitLen;
    if (sign) {
        ascii[0] = ac.ascii_minus;
    }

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
    const printedDigitLen = imax(digitLen, 1);
    const expSignByte: u8 = if (eExp < 0) ac.ascii_minus else ac.ascii_plus;
    const expDigitLen = imax(calc.digitLen_int_32(eExpAbs), 1);
    const totalLen = signLen + decimalPointLen + printedDigitLen + 1 + 1 + expDigitLen;
    if (sign) {
        ascii[0] = ac.ascii_minus;
    }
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
    const i: i64 = if (isZero) signLen + 1 + (if (zerExpAdjustment == 0) @as(i64, 0) else 1 + zerExpAdjustment) else blk: {
        const leftOfRadixPointCount = 1 + fnzExpAdjustment;
        const decimalPointLen: i64 = if (digitLen > leftOfRadixPointCount) 1 else 0;
        const expAlignZeroCount = imin(imax(0, 1 + fnzExpAdjustment - digitLen), 2);
        break :blk signLen + decimalPointLen + digitLen + expAlignZeroCount;
    };

    const totalLen = i + (if (adjustedExp == 0) @as(i64, 0) else 1 + 1 + expDigitLen);

    if (sign) {
        ascii[0] = ac.ascii_minus;
    }
    if (isZero) {
        ascii[@intCast(signLen)] = ac.ascii_0;
        if (zerExpAdjustment > 0) {
            ascii[@intCast(signLen + 1)] = ac.ascii_dot;
            ascii[@intCast(signLen + 2)] = ac.ascii_0;
            if (zerExpAdjustment > 1) {
                ascii[@intCast(signLen + 3)] = ac.ascii_0;
            }
        }
    } else {
        const leftOfRadixPointCount = 1 + fnzExpAdjustment;
        const decimalPointLen: i64 = if (digitLen > leftOfRadixPointCount) 1 else 0;
        const expAlignZeroCount = imin(imax(0, 1 + fnzExpAdjustment - digitLen), 2);

        ipp.u128ToASCII(digitLen, u128v, ascii, signLen + decimalPointLen);

        if (expAlignZeroCount >= 1) {
            const startZeroIdx = signLen + decimalPointLen + digitLen;
            if (expAlignZeroCount > 1) {
                ascii[@intCast(startZeroIdx)] = ac.ascii_0;
                ascii[@intCast(startZeroIdx + 1)] = ac.ascii_0;
            } else {
                ascii[@intCast(startZeroIdx)] = ac.ascii_0;
            }
        } else if (digitLen > leftOfRadixPointCount) {
            var j: i64 = 0;
            while (j < leftOfRadixPointCount) : (j += 1) {
                ascii[@intCast(signLen + j)] = ascii[@intCast(signLen + j + 1)];
            }
            ascii[@intCast(signLen + leftOfRadixPointCount)] = ac.ascii_dot;
        }
    }

    if (adjustedExp != 0) {
        ascii[@intCast(i)] = ac.ascii_E;
        ascii[@intCast(i + 1)] = expSign;
        ipp.uIntToASCII(expDigitLen, adjustedExpAbs, ascii, i + 2);
    }
    return totalLen;
}

fn toCoefficientQExpString(sign: bool, qExp: i64, u128v: U128, digitLen: i64, ascii: []u8) i64 {
    const signLen: i64 = if (sign) 1 else 0;
    const qExpAbs = if (qExp < 0) -qExp else qExp;
    const printedDigitLen = imax(digitLen, 1);
    const expSignByte: u8 = if (qExp < 0) ac.ascii_minus else ac.ascii_plus;
    const expDigitLen = imax(calc.digitLen_int_32(qExpAbs), 1);
    const totalLen = signLen + printedDigitLen + 1 + 1 + expDigitLen;
    if (sign) {
        ascii[0] = ac.ascii_minus;
    }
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

// FORMAT_INTEL_LIBBID, the text of Intel libbid's bid128_to_string: the coefficient and
// qExp form with a sign always, + or -.
fn toIntelLibbidString(sign: bool, qExp: i64, u128v: U128, digitLen: i64, ascii: []u8) i64 {
    ascii[0] = if (sign) ac.ascii_minus else ac.ascii_plus;
    return 1 + toCoefficientQExpString(false, qExp, u128v, digitLen, ascii[1..]);
}

// FORMAT_INTEL_LIBBID's infinities and NaNs: +Inf, -Inf, +NaN, -NaN, +SNaN, -SNaN. A NaN's
// payload is not shown, as bid128_to_string does not show it.
fn toIntelLibbidNonFinite(x: D128, ascii: []u8) i64 {
    const signBit = d.d128_signBit(x);
    const index: i64 = if (d.d128_isINF(x)) 0 else (if (d.d128_isNotSNAN(x)) 2 else 4);
    return copyLiteral(ascii, INTEL_LIBBID_SPECIAL_STRINGS[@intCast(index + signBit)]);
}

// MARK: - Tests

const parse = @import("d128_parse.zig");
