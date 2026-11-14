//! Fast unsigned-integer → ASCII rendering via magic reciprocals (divide by
//! powers of 10 with multiply+shift). The C relies on `-fwrapv`; Zig has no such
//! global, so the reductions use explicit wrapping ops (`*%`/`-%`/`+%`) and the
//! `<<32` limb assembly goes through the u64 bit pattern.

const std = @import("std");
const ac = @import("d128_constants.zig");
const tier0 = @import("../primitive/tier0.zig");
const U128 = @import("../primitive/u128.zig").U128;

const ushr_64_64 = tier0.ushr_64_64;
const umulHi = tier0.umulHi_64_64x64;
const hi32_64 = tier0.hi32_64;

const M_U32_DIV_1E1: i64 = 0xCCCCCCCD;
const S_U32_DIV_1E1: i64 = 35;
const M_U32_DIV_1E2: i64 = 0x51EB851F;
const S_U32_DIV_1E2: i64 = 37;
const M_U64_DIV_1E4: i64 = 0x346DC5D63886594B;
const S_U64_DIV_1E4_HI: i64 = 11;
const M_U64_DIV_1E8: i64 = @bitCast(@as(u64, 0xABCC77118461CEFD));
const S_U64_DIV_1E8_HI: i64 = 26;
const DIVISOR_1E8: i64 = 100000000;

inline fn setDigit(ascii: []u8, idx: i64, digit: i64) void {
    ascii[@intCast(idx)] = @as(u8, @intCast(digit)) + ac.ascii_0;
}
inline fn u(x: i64) u64 {
    return @bitCast(x);
}

pub fn uIntToASCII(digitPrintCount: i64, uu: i64, ascii: []u8, off: i64) void {
    std.debug.assert(uu >= 0);
    u64ToASCII(digitPrintCount, uu, ascii, off);
}

pub fn u64ToASCII(digitPrintCount: i64, value: i64, ascii: []u8, off: i64) void {
    var digitsRemaining = digitPrintCount;
    var ich = off + digitsRemaining;
    var t = value;
    while (digitsRemaining >= 8) {
        const q = ushr_64_64(umulHi(t, M_U64_DIV_1E8), S_U64_DIV_1E8_HI);
        const r = t -% q *% DIVISOR_1E8;
        t = q;
        render8DigitsBeforeIndex(r, ascii, ich);
        ich -= 8;
        digitsRemaining -= 8;
    }
    if (digitsRemaining > 0) {
        renderTailDigitsBeforeIndex(digitsRemaining, t, ascii, ich);
    }
}

pub fn u128ToASCII(digitPrintCount: i64, value: U128, ascii: []u8, off: i64) void {
    var hi = value.dw1();
    var lo = value.dw0();
    var ich = off + digitPrintCount;
    var remainingDigitCount = digitPrintCount;
    const mask32: i64 = 0xFFFFFFFF;

    while (hi != 0) {
        // Schoolbook division of (hi, lo) by 1e8, eight digits at a time.
        const q2 = ushr_64_64(umulHi(hi, M_U64_DIV_1E8), S_U64_DIV_1E8_HI);
        const r2 = hi -% q2 *% DIVISOR_1E8;
        const s2: i64 = @bitCast((u(r2) << 32) | u(hi32_64(lo)));
        const q1 = ushr_64_64(umulHi(s2, M_U64_DIV_1E8), S_U64_DIV_1E8_HI);
        const r1 = s2 -% q1 *% DIVISOR_1E8;
        const s1: i64 = @bitCast((u(r1) << 32) | u(lo & mask32));
        const q0 = ushr_64_64(umulHi(s1, M_U64_DIV_1E8), S_U64_DIV_1E8_HI);
        const r0 = s1 -% q0 *% DIVISOR_1E8;

        // q1<<32 may exceed the signed range: assemble via the u64 bit pattern.
        lo = @bitCast((u(q1) << 32) +% u(q0));
        hi = q2;
        render8DigitsBeforeIndex(r0, ascii, ich);
        ich -= 8;
        remainingDigitCount -= 8;
    }
    while (remainingDigitCount >= 8) {
        const q = ushr_64_64(umulHi(lo, M_U64_DIV_1E8), S_U64_DIV_1E8_HI);
        const r = lo -% q *% DIVISOR_1E8;
        lo = q;
        render8DigitsBeforeIndex(r, ascii, ich);
        ich -= 8;
        remainingDigitCount -= 8;
    }
    if (remainingDigitCount > 0) {
        renderTailDigitsBeforeIndex(remainingDigitCount, lo, ascii, ich);
    }
}

fn render8DigitsBeforeIndex(dw: i64, ascii: []u8, offMaxx: i64) void {
    const abcd = ushr_64_64(umulHi(dw, M_U64_DIV_1E4), S_U64_DIV_1E4_HI);
    const efgh = dw -% abcd *% 10000;

    const ab = ushr_64_64(abcd *% M_U32_DIV_1E2, S_U32_DIV_1E2);
    const cd = abcd -% ab *% 100;
    const ef = ushr_64_64(efgh *% M_U32_DIV_1E2, S_U32_DIV_1E2);
    const gh = efgh -% ef *% 100;

    const a = ushr_64_64(ab *% M_U32_DIV_1E1, S_U32_DIV_1E1);
    const b = ab -% a *% 10;
    const c = ushr_64_64(cd *% M_U32_DIV_1E1, S_U32_DIV_1E1);
    const d = cd -% c *% 10;
    const e = ushr_64_64(ef *% M_U32_DIV_1E1, S_U32_DIV_1E1);
    const f = ef -% e *% 10;
    const g = ushr_64_64(gh *% M_U32_DIV_1E1, S_U32_DIV_1E1);
    const h = gh -% g *% 10;

    setDigit(ascii, offMaxx - 8, a);
    setDigit(ascii, offMaxx - 7, b);
    setDigit(ascii, offMaxx - 6, c);
    setDigit(ascii, offMaxx - 5, d);
    setDigit(ascii, offMaxx - 4, e);
    setDigit(ascii, offMaxx - 3, f);
    setDigit(ascii, offMaxx - 2, g);
    setDigit(ascii, offMaxx - 1, h);
}

pub fn renderTailDigitsBeforeIndex(renderDigitCount: i64, value: i64, ascii: []u8, offMaxx: i64) void {
    var t = value;
    var remainingDigitCount = renderDigitCount;
    var ib = offMaxx;

    while (remainingDigitCount >= 4) {
        const t0 = ushr_64_64(umulHi(t, M_U64_DIV_1E4), S_U64_DIV_1E4_HI);
        const abcd = t -% t0 *% 10000;
        t = t0;
        const ab = ushr_64_64(abcd *% M_U32_DIV_1E2, S_U32_DIV_1E2);
        const cd = abcd -% ab *% 100;
        const a = ushr_64_64(ab *% M_U32_DIV_1E1, S_U32_DIV_1E1);
        const b = ab -% a *% 10;
        const c = ushr_64_64(cd *% M_U32_DIV_1E1, S_U32_DIV_1E1);
        const d = cd -% c *% 10;
        setDigit(ascii, ib - 4, a);
        setDigit(ascii, ib - 3, b);
        setDigit(ascii, ib - 2, c);
        setDigit(ascii, ib - 1, d);
        ib -= 4;
        remainingDigitCount -= 4;
    }
    while (remainingDigitCount > 0) {
        const divTen = ushr_64_64(t *% 0xCCCCCCCD, 35);
        const digit = t -% divTen *% 10;
        ib -= 1;
        setDigit(ascii, ib, digit);
        t = divTen;
        remainingDigitCount -= 1;
    }
}

const expectEqualStrings = std.testing.expectEqualStrings;

test "u64ToASCII renders digits" {
    var buf: [32]u8 = undefined;
    u64ToASCII(10, 1234567890, &buf, 0);
    try expectEqualStrings("1234567890", buf[0..10]);
    u64ToASCII(3, 7, &buf, 0);
    try expectEqualStrings("007", buf[0..3]); // zero-padded to digitPrintCount
}

test "u128ToASCII renders wide values" {
    var buf: [48]u8 = undefined;
    const big = U128{ .v = std.math.pow(u128, 10, 34) - 1 }; // 34 nines
    u128ToASCII(34, big, &buf, 0);
    try expectEqualStrings("9999999999999999999999999999999999", buf[0..34]);
    const mixed = U128{ .v = 123456789012345678901234567890 }; // 30 digits
    u128ToASCII(30, mixed, &buf, 0);
    try expectEqualStrings("123456789012345678901234567890", buf[0..30]);
}
