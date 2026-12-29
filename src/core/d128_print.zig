// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! decimal128 to-string formatting. `d128_format` is the boundary entry. Its style codes
//! are the canonical package-boundary values, consistent with the Int-only Core
//! boundary: FORMAT_AUTO, the GDAS to-scientific form (plain when the exponent is <= 0
//! and the adjusted exponent is >= -6, scientific otherwise); FORMAT_EXPONENTIAL;
//! FORMAT_ENGINEERING; FORMAT_COEFFICIENT_QEXP, the raw coefficient and qExp; and
//! FORMAT_INTEL_LIBBID, the text of Intel libbid's bid128_to_string.
//!
//! In Zig: the 8-digit path, the 16-digit integer path and the 64-bit plain paths write
//! straight into `out`; the rest renders into a 64-byte scratch buffer, then copies to
//! the caller's NUL-terminated output.

const std = @import("std");
const builtin = @import("builtin");
const d = @import("d128.zig");
const D128 = d.D128;
const ac = @import("d128_constants.zig");
const ipp = @import("integer_parse_print.zig");
const calc = @import("../primitive/calc_bit_len_digit_len.zig");
const arith = @import("../primitive/u128_arith.zig");
const U128 = @import("../primitive/u128.zig").U128;
const verify = @import("../verify.zig").verify;
const umulHi_64_64x64 = @import("../primitive/tier0.zig").umulHi_64_64x64;
const ascii4Digits = @import("ascii_4_digits.zig").ascii4Digits;
const pow10_128_dw0 = @import("../primitive/primitive_tables.zig").pow10_128_dw0;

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

// MARK: - 64-bit coefficient fast path
//
// Plain output (an integer, or digits with a decimal point and no exponent) of a finite
// value whose coefficient fits in 64 bits (at most 20 digits) is written straight into
// `out` with 8-byte word stores. The coefficient becomes up to three 8-digit lanes held
// in registers: l0 (top, at most 4 digits), l1, l2 (low 8 digits), read as a
// 24-digit, zero-padded digit string. A lane is one 64-bit word whose bytes are ASCII
// digits, first digit in the low byte. Any 8-digit window of the digit string is a
// funnel shift across two lanes, so nothing is read back from memory. Each store may
// write up to 7 bytes past the ASCII digits it owns; the next store or the NUL
// overwrites them. The furthest byte written is out[31], inside the 64-byte `out`
// contract. Everything else goes to renderDecimalFull.

const LANE_DIGIT_ZEROS: u64 = 0x3030303030303030;
const LANE_ZERO_POINT_ZEROS: u64 = 0x3030303030302E30; // "0.000000"
const M_U64_DIV_1E4_LANE: u64 = 0x346DC5D63886594B;
const M_U64_DIV_1E8_LANE: u64 = 0xABCC77118461CEFD;
const U64_1E8: u64 = 100000000;

const Lanes64 = struct {
    l0: u64,
    l1: u64,
    l2: u64,
};

inline fn mulHiLane(a: u64, b: u64) u64 {
    return @bitCast(umulHi_64_64x64(@bitCast(a), @bitCast(b)));
}

/// Renders `x` as text in `formatStyle`, one of the `FORMAT_*` styles. Writes into
/// `out` (NUL-terminated; `out` must hold >= 64 bytes) and returns the string
/// length.
pub inline fn d128_format(out: []u8, x: D128, formatStyle: i64) i64 {
    verify(out.len >= 64, "d128_format: out must hold 64 bytes");
    return formatDigitPaths(out.ptr, x, formatStyle);
}

/// Writes the 8 bytes of `lane` to out[at..at+8], low byte first, on any host byte order.
inline fn storeLane(buffer: [*]u8, at: i64, lane: u64) void {
    const i: usize = @intCast(at);
    std.mem.writeInt(u64, buffer[i..][0..8], lane, .little);
}

/// v < 1e8 -> its 8 decimal digits as one lane: v / 1e4 by multiply-high, then one
/// ASCII_4_DIGIT_TABLE entry for each half.
inline fn ascii8Digits(v: u64) u64 {
    const hi = mulHiLane(v, M_U64_DIV_1E4_LANE) >> 11;
    return @as(u64, ascii4Digits(hi)) | (@as(u64, ascii4Digits(v - hi * 10000)) << 32);
}

/// Builds only the lanes `u` needs: one below 1e8, two below 1e16, else three.
inline fn u64ToLanes(u: u64) Lanes64 {
    var r = Lanes64{ .l0 = 0, .l1 = 0, .l2 = 0 };
    if (u < U64_1E8) {
        r.l2 = ascii8Digits(u);
    } else if (u < U64_1E8 * U64_1E8) {
        const q1 = mulHiLane(u, M_U64_DIV_1E8_LANE) >> 26;
        r.l2 = ascii8Digits(u - q1 * U64_1E8);
        r.l1 = ascii8Digits(q1);
    } else {
        const q1 = mulHiLane(u, M_U64_DIV_1E8_LANE) >> 26;
        r.l2 = ascii8Digits(u - q1 * U64_1E8);
        const q2 = mulHiLane(q1, M_U64_DIV_1E8_LANE) >> 26;
        r.l1 = ascii8Digits(q1 - q2 * U64_1E8);
        r.l0 = ascii8Digits(q2);
    }
    return r;
}

/// The 8 ASCII digits starting at position p (0..23) of the 24-digit string.
inline fn laneWindow(lanes: Lanes64, p: i64) u64 {
    const k = p >> 3;
    const r: u6 = @intCast((p & 7) << 3);
    const a = if (k == 0) lanes.l0 else (if (k == 1) lanes.l1 else lanes.l2);
    const b = if (k == 0) lanes.l1 else (if (k == 1) lanes.l2 else @as(u64, 0));
    return (a >> r) | ((b << (56 - r)) << 8);
}

/// Integer output of coefficient u (sign length s): writes out and the NUL, returns the length.
fn renderIntegerU64(out: [*]u8, s: i64, u: u64) i64 {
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
fn renderDecimalU64(out: [*]u8, s: i64, u: u64, n: i64, f: i64) i64 {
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

// MARK: - 8-digit path: coefficient below 10^8, qExp from -6 to 0
//
// Every style d128_format takes it for writes these values in plain notation: the
// digits, with a point inside them or after "0." and zeros. No branch depends on the
// value. ascii8Digits gives all eight digits as ASCII digits, zeros on the left, the last
// in the top byte. Two overlapping 8-byte stores write the result. The first, at
// out + s, is the shown digits, contiguous: the lane shifted down past the digits not
// shown. The second, at the point's place, is the point followed by the f digits after
// it (the lane's top f bytes), and writes those digits again one byte to the right. With
// f = 0 the point lands where the NUL then goes. The sign, at out[0], only moves where
// the stores land. The bytes past the result are scratch inside the 64 bytes out must
// hold (the furthest is out[16]). The masks on the shift counts change no value.
//
// This replaced building the result in one register (the digits after the point moved
// up a byte by masks, the point ORed in, and a byte store for the last digit when the
// point pushed it off the word), 2.7 -> 2.3 ns on the 8-digit rows; that had replaced
// exact-length stores with a scratch buffer, 3.9 -> 2.75 ns (M3 Pro).

/// Plain output of c < 10^8 with f = -qExp (0..6) digits after the point, after a sign
/// of length s (0 or 1): writes out and the NUL, returns the length.
inline fn renderDecimal8Digits(out: [*]u8, s: u64, f: u64, c: u64) i64 {
    const w = ascii8Digits(c);
    const c1 = c | 1;
    const t: u64 = (64 - @as(u64, @clz(c1))) * 1233 >> 12;
    const n: u64 = t + @intFromBool(c1 >= @as(u64, @bitCast(pow10_128_dw0(@intCast(t))))); // digits, 1 for zero
    // Digits shown: the significant ones, and zeros up to the units place when the point
    // is to the left of them (0.05, 0.00).
    const shown: u64 = if (n > f + 1) n else f + 1;
    const dot: u64 = (f + 7) >> 3; // points in the output: 1 if f is not zero
    const total = shown + dot;

    // Digits: the shown ones, contiguous, from the bottom byte. Point: the point, then
    // the f digits after it (the lane's top f bytes), stored over the digits from the
    // point's place on. With f = 0 the point lands where the NUL goes.
    const digits = w >> sh(8 *% (8 -% shown));
    const point = ((w >> sh(8 *% (8 -% f))) << 8) | @as(u64, ac.ascii_dot);
    const before = shown - f;

    out[0] = ac.ascii_minus; // overwritten by the first digit unless the sign is set
    storeLane(out, @intCast(s), digits);
    storeLane(out, @intCast(s + before), point);
    out[s + total] = 0;
    return @intCast(s + total);
}

/// A shift count masked to 0..63.
inline fn sh(v: u64) u6 {
    return @truncate(v);
}

// MARK: - 16-digit integer path: coefficient from 10^8 to below 10^16, qExp 0
//
// Every style d128_format takes it for writes these integers in plain notation. The
// coefficient splits into hi = c / 10^8 (1 to 8 digits, by multiply-high) and lo, its
// last eight digits; ascii8Digits gives each as one lane of eight ASCII digits. The hi
// lane, shifted down past its leading zeros, is stored at out + s; the lo lane, always
// eight digits, is stored right after hi's digits, over the zero bytes the first store
// left past them. Two 8-byte stores and the NUL; no branch depends on the value. The
// bytes written stay inside the 64 bytes out must hold: the NUL, the last, is at most
// out[17].

const U64_1E16: u64 = U64_1E8 * U64_1E8; // 10^16

/// Integer output of 10^8 <= c < 10^16 after a sign of length s (0 or 1): writes out
/// and the NUL, returns the length.
inline fn renderInteger16Digits(out: [*]u8, s: u64, c: u64) i64 {
    const hi = mulHiLane(c, M_U64_DIV_1E8_LANE) >> 26;
    const lo = c - hi * U64_1E8;
    const t: u64 = (64 - @as(u64, @clz(hi))) * 1233 >> 12;
    const nh: u64 = t + @intFromBool(hi >= @as(u64, @bitCast(pow10_128_dw0(@intCast(t))))); // hi's digits, 1 to 8
    out[0] = ac.ascii_minus; // overwritten by the first digit unless the sign is set
    storeLane(out, @intCast(s), ascii8Digits(hi) >> sh(8 *% (8 -% nh)));
    storeLane(out, @intCast(s + nh), ascii8Digits(lo));
    out[s + nh + 8] = 0;
    return @intCast(s + nh + 8);
}

// d128_format's entry: D128 in two registers (callconv(.c) and an extern struct), the
// 8-digit path and the 16-digit integer path inline, the rest in renderDecimalGeneral,
// reached by a tail call, so these two do not set up the frame (and save the registers)
// that the others need. Each path's tests are one branch-free chain and one branch
// (pathCondition); left to LLVM, they become a branch per test, shared between the two
// paths, and the 8-digit path then costs more through Decimal128.format.
noinline fn formatDigitPaths(out: [*]u8, x: D128, formatStyle: i64) callconv(.c) i64 {
    if ((formatStyle == FORMAT_AUTO) or (formatStyle == FORMAT_ENGINEERING)) {
        const c = d.d128_u128(x);
        const qExp = d.d128_qExp(x);
        const cu: u64 = @bitCast(c.dw0());
        // No finite test: a non-finite value has NON_FINITE_BIAS in its coefficient's
        // high bits (and a qExp above the finite range), so both path tests reject it.
        const hiZero = @intFromBool(c.dw1() == 0);
        const eightDigitPath = hiZero & @intFromBool(cu < U64_1E8) &
            @intFromBool(@as(u64, @bitCast(qExp - MIN_PLAIN_EXPONENT)) <= @as(u64, @bitCast(-MIN_PLAIN_EXPONENT)));
        if (pathCondition(eightDigitPath) != 0) {
            const s: u64 = if (d.d128_signFlag(x)) 1 else 0;
            return renderDecimal8Digits(out, s, @bitCast(-qExp), cu);
        }
        const sixteenDigitIntegerPath = hiZero & @intFromBool(qExp == 0) & @intFromBool(cu < U64_1E16);
        if (pathCondition(sixteenDigitIntegerPath) != 0) {
            const s: u64 = if (d.d128_signFlag(x)) 1 else 0;
            return renderInteger16Digits(out, s, cu);
        }
    }
    return @call(generalPathCall, renderDecimalGeneral, .{ out, x, formatStyle });
}

// The general path is a tail call where the compiler can make one and the D128 arrives
// in registers. Zig's own x86_64 backend (Debug builds on x86_64) cannot make one. On
// Windows x64 the C calling convention passes a 16-byte struct by reference, a pointer
// to a copy in the caller's frame, which a tail call would release before the callee
// reads it. Elsewhere it is an ordinary call.
const generalPathCall: std.builtin.CallModifier =
    if (builtin.zig_backend == .stage2_llvm and !(builtin.os.tag == .windows and builtin.cpu.arch == .x86_64))
        .always_tail
    else
        .auto;

/// A path condition (0 or 1), passed through an empty asm statement so that LLVM
/// computes it whole and branches once on it. It changes no value.
inline fn pathCondition(v: u1) u64 {
    return asm (""
        : [ret] "=r" (-> u64),
        : [v] "0" (@as(u64, v)),
    );
}

noinline fn renderDecimalGeneral(out: [*]u8, x: D128, formatStyle: i64) callconv(.c) i64 {
    if (((formatStyle == FORMAT_AUTO) or (formatStyle == FORMAT_ENGINEERING)) and d.d128_isFinite(x)) {
        const c = d.d128_u128(x);
        if (c.dw1() == 0) {
            const s: i64 = if (d.d128_signFlag(x)) 1 else 0;
            const qExp = d.d128_qExp(x);
            out[0] = ac.ascii_minus;
            if (qExp == 0) {
                return renderIntegerU64(out, s, @bitCast(c.dw0()));
            }
            const n = calc.digitLen_int_128(c.dw0(), 0);
            const eExp = qExp + (if (n == 0) 0 else n - 1);
            if ((qExp < 0) and (eExp >= MIN_PLAIN_EXPONENT)) {
                return renderDecimalU64(out, s, @bitCast(c.dw0()), n, -qExp);
            }
        }
    }
    return renderDecimalFull(out, x, formatStyle);
}

noinline fn renderDecimalFull(out: [*]u8, x: D128, formatStyle: i64) i64 {
    var ascii: [64]u8 = undefined;
    ascii[0] = ac.ascii_minus;
    var len: i64 = undefined;
    if (d.d128_isFinite(x)) {
        len = toFiniteString(&ascii, d.d128_signFlag(x), d.d128_qExp(x), d.d128_u128(x), formatStyle);
    } else if (formatStyle == FORMAT_INTEL_LIBBID) {
        len = toIntelLibbidNonFinite(&ascii, x);
    } else {
        len = toNonFiniteString(&ascii, x);
    }
    var i: usize = 0;
    while (i < @as(usize, @intCast(len))) : (i += 1) {
        out[i] = ascii[i];
    }
    out[@intCast(len)] = 0;
    return len;
}

fn copyLiteral(ascii: []u8, s: []const u8) i64 {
    var n: usize = 0;
    while (n < s.len) : (n += 1) {
        ascii[n] = s[n];
    }
    return @intCast(s.len);
}

fn toNonFiniteString(ascii: []u8, x: D128) i64 {
    const signBit = d.d128_signBit(x);
    if (d.d128_isInfinite(x)) {
        return copyLiteral(ascii, SPECIAL_VALUE_STRINGS[@intCast(signBit)]);
    }
    const snanBit: i64 = if (d.d128_isNotSignaling(x)) 0 else 1;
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

    ipp.renderU128(ascii, i, digitLen, nanPayload);
    return totalLen;
}

fn toFiniteString(ascii: []u8, sign: bool, qExp: i64, u128v: U128, formatStyle: i64) i64 {
    const digitLen = calc.digitLen_int_128(u128v.dw0(), u128v.dw1());
    const eExp = qExp + (if (digitLen == 0) 0 else digitLen - 1);
    if (formatStyle == FORMAT_COEFFICIENT_QEXP) {
        return toCoefficientQExpString(ascii, sign, qExp, u128v, digitLen);
    }
    if (formatStyle == FORMAT_INTEL_LIBBID) {
        return toIntelLibbidString(ascii, sign, qExp, u128v, digitLen);
    }
    if (formatStyle != FORMAT_EXPONENTIAL) {
        if (qExp == 0) {
            return toIntegerString(ascii, sign, u128v);
        }
        if ((qExp < 0) and (eExp >= MIN_PLAIN_EXPONENT)) {
            return toDecimalPointString(ascii, sign, qExp, u128v, digitLen);
        }
        if (formatStyle == FORMAT_ENGINEERING) {
            return toEngineeringString(ascii, sign, eExp, u128v, digitLen);
        }
    }
    return toExponentialString(ascii, sign, eExp, u128v, digitLen);
}

fn toIntegerString(ascii: []u8, sign: bool, u128v: U128) i64 {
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
    ipp.renderU128(ascii, signBit, digitLen, u128v);
    return signBit + digitLen;
}

fn toDecimalPointString(ascii: []u8, sign: bool, qExp: i64, u128v: U128, digitLen: i64) i64 {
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
        ipp.renderU128(ascii, signLen + leadingZeroCount + 1, digitLen, u128v);
        return totalLen;
    }

    ipp.renderU128(ascii, signLen, digitLen, u128v);
    const iDot = totalLen - digitsRightOfDecimal - 1;
    var i = totalLen - 1;
    while (i > iDot) : (i -= 1) {
        ascii[@intCast(i)] = ascii[@intCast(i - 1)];
    }
    ascii[@intCast(iDot)] = ac.ascii_dot;
    return totalLen;
}

/// Writes the n digits (1 to 4) of an exponent magnitude e < 10^4 to ascii[at..at+n]:
/// one ASCII_4_DIGIT_TABLE entry, its leading zeros shifted out, in one 4-byte store.
/// The store's last 4 - n bytes land past the digits; every caller writes the exponent
/// last, at the end of the string, into renderDecimalFull's 64-byte buffer (the longest
/// string is 42 bytes), so they are inside it and never read.
inline fn renderExponentDigits(ascii: []u8, at: i64, e: i64, n: i64) void {
    verify((e >= 0) and (e < 10000) and (n >= 1) and (n <= 4), "");
    const i: usize = @intCast(at);
    std.mem.writeInt(u32, ascii[i..][0..4], ascii4Digits(@intCast(e)) >> @intCast(8 * (4 - n)), .little);
}

fn toExponentialString(ascii: []u8, sign: bool, eExp: i64, u128v: U128, digitLen: i64) i64 {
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
    ipp.renderU128(ascii, signLen + decimalPointLen, printedDigitLen, u128v);
    if (decimalPointLen > 0) {
        ascii[@intCast(signLen)] = ascii[@intCast(signLen + 1)];
        ascii[@intCast(signLen + 1)] = ac.ascii_dot;
    }
    const iE = signLen + decimalPointLen + printedDigitLen;
    ascii[@intCast(iE)] = ac.ascii_E;
    ascii[@intCast(iE + 1)] = expSignByte;
    renderExponentDigits(ascii, totalLen - expDigitLen, eExpAbs, expDigitLen);
    return totalLen;
}

fn toEngineeringString(ascii: []u8, sign: bool, eExp: i64, u128v: U128, digitLen: i64) i64 {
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

        ipp.renderU128(ascii, signLen + decimalPointLen, digitLen, u128v);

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
        renderExponentDigits(ascii, i + 2, adjustedExpAbs, expDigitLen);
    }
    return totalLen;
}

fn toCoefficientQExpString(ascii: []u8, sign: bool, qExp: i64, u128v: U128, digitLen: i64) i64 {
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
    ipp.renderU128(ascii, signLen, printedDigitLen, u128v);
    i += printedDigitLen;
    ascii[@intCast(i)] = ac.ascii_E;
    i += 1;
    ascii[@intCast(i)] = expSignByte;
    i += 1;
    renderExponentDigits(ascii, i, qExpAbs, expDigitLen);
    i += expDigitLen;
    verify(i == totalLen, "");
    return totalLen;
}

// FORMAT_INTEL_LIBBID, the text of Intel libbid's bid128_to_string: the coefficient and
// qExp form with a sign always, + or -.
fn toIntelLibbidString(ascii: []u8, sign: bool, qExp: i64, u128v: U128, digitLen: i64) i64 {
    ascii[0] = if (sign) ac.ascii_minus else ac.ascii_plus;
    return 1 + toCoefficientQExpString(ascii[1..], false, qExp, u128v, digitLen);
}

// FORMAT_INTEL_LIBBID's infinities and NaNs: +Inf, -Inf, +NaN, -NaN, +SNaN, -SNaN. A NaN's
// payload is not shown, as bid128_to_string does not show it.
fn toIntelLibbidNonFinite(ascii: []u8, x: D128) i64 {
    const signBit = d.d128_signBit(x);
    const index: i64 = if (d.d128_isInfinite(x)) 0 else (if (d.d128_isNotSignaling(x)) 2 else 4);
    return copyLiteral(ascii, INTEL_LIBBID_SPECIAL_STRINGS[@intCast(index + signBit)]);
}

// MARK: - Tests

const parse = @import("d128_parse.zig");

fn expectSameAsGeneralWriter(x: D128, style: i64, got: []const u8, gotLen: i64) !void {
    var want: [64]u8 = undefined;
    const wantLen = renderDecimalFull(&want, x, style);
    try std.testing.expectEqual(wantLen, gotLen);
    try std.testing.expectEqualStrings(want[0..@intCast(wantLen)], got[0..@intCast(gotLen)]);
    try std.testing.expectEqual(@as(u8, 0), got[@intCast(gotLen)]);
}

test "eightDigitPathMatchesGeneralWriter" {
    // Every coefficient below 200000 at every qExp from -6 to 0, both signs, auto and
    // engineering: d128_format's text and length equal renderDecimalFull's, and the
    // 8-digit path writes nothing past out[15].
    var out: [64]u8 = undefined;
    const styles = [_]i64{ FORMAT_AUTO, FORMAT_ENGINEERING };
    var c: i64 = 0;
    while (c < 200000) : (c += 1) {
        var qExp: i64 = -6;
        while (qExp <= 0) : (qExp += 1) {
            for ([_]bool{ false, true }) |sign| {
                const x = D128.from_sign_qexp_coeff(sign, qExp, .{ .v = @intCast(c) });
                for (styles) |style| {
                    @memset(out[16..], 0xAA);
                    const n = d128_format(&out, x, style);
                    try expectSameAsGeneralWriter(x, style, &out, n);
                    for (out[16..]) |b| try std.testing.expectEqual(@as(u8, 0xAA), b);
                }
            }
        }
    }
}

test "plainPaths64MatchGeneralWriter" {
    // The 64-bit plain paths past the 8-digit one: coefficients at the edges of every
    // power of ten below 2^64 and pseudo-random ones, qExp from -8 to 1, both signs.
    var out: [64]u8 = undefined;
    var coeffs: [256]u64 = undefined;
    var k: usize = 0;
    var p: u64 = 1;
    var i: usize = 0;
    while (i < 20) : (i += 1) {
        coeffs[k] = p -% 1;
        coeffs[k + 1] = p;
        coeffs[k + 2] = p +% 1;
        coeffs[k + 3] = p *% 5;
        k += 4;
        p *%= 10;
    }
    coeffs[k] = std.math.maxInt(u64);
    k += 1;
    var r: u64 = 0x9E3779B97F4A7C15;
    while (k < coeffs.len) : (k += 1) {
        r = r *% 6364136223846793005 +% 1442695040888963407;
        coeffs[k] = r >> @intCast(r % 61);
    }
    for (coeffs) |cv| {
        var qExp: i64 = -8;
        while (qExp <= 1) : (qExp += 1) {
            for ([_]bool{ false, true }) |sign| {
                const x = D128.from_sign_qexp_coeff(sign, qExp, .{ .v = cv });
                for ([_]i64{ FORMAT_AUTO, FORMAT_ENGINEERING }) |style| {
                    var n = d128_format(&out, x, style);
                    try expectSameAsGeneralWriter(x, style, &out, n);
                    n = renderDecimalGeneral(&out, x, style);
                    try expectSameAsGeneralWriter(x, style, &out, n);
                }
            }
        }
    }
}
