//! Integer-to-ASCII rendering for the print routines: 64- and 128-bit magnitudes via
//! reciprocal-multiply digit extraction, 8 digits at a time, then the tail. Print-only,
//! despite the name. The magic constants divide by powers of 10; dwords are signed
//! i64, and sign-bit-set constants are written from the unsigned value they
//! represent.
//!
//! In Zig: there is no global -fwrapv as in C, so the reductions use explicit wrapping
//! ops (*% / -% / +%), and the << 32 limb assembly goes through the u64 bit pattern.

const std = @import("std");
const ac = @import("d128_constants.zig");
const tier0 = @import("../primitive/tier0.zig");
const U128 = @import("../primitive/u128.zig").U128;

const ushr_64_64 = tier0.ushr_64_64;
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

pub fn uIntToASCII(digitPrintCount: i64, uu: i64, ascii: []u8, off: i64) void {
    std.debug.assert(uu >= 0);
    u64ToASCII(digitPrintCount, uu, ascii, off);
}

/// Render the low `digitPrintCount` decimal digits of `value` into `ascii`
/// starting at `off`. Returns `digitPrintCount`.
pub fn u64ToASCII(digitPrintCount: i64, value: i64, ascii: []u8, off: i64) void {
    var digitsRemaining = digitPrintCount;
    var ich = off + digitsRemaining;
    var t = value;
    while (digitsRemaining >= 8) {
        const q = ushr_64_64(tier0.umulHi_64_64x64(t, M_U64_DIV_1E8), S_U64_DIV_1E8_HI);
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

/// Render the low `digitPrintCount` decimal digits of `value` into `ascii`
/// starting at `off`. Returns `digitPrintCount`.
pub fn u128ToASCII(digitPrintCount: i64, value: U128, ascii: []u8, off: i64) void {
    var hi = value.dw1();
    var lo = value.dw0();
    var ich = off + digitPrintCount;
    var remainingDigitCount = digitPrintCount;
    const mask32: i64 = 0xFFFFFFFF;

    while (hi != 0) {
        // Schoolbook division of (hi, lo) by 1e8, eight digits at a time.
        const q2 = ushr_64_64(tier0.umulHi_64_64x64(hi, M_U64_DIV_1E8), S_U64_DIV_1E8_HI);
        const r2 = hi -% q2 *% DIVISOR_1E8;
        const s2: i64 = @bitCast((@as(u64, @bitCast(r2)) << 32) | @as(u64, @bitCast(hi32_64(lo))));
        const q1 = ushr_64_64(tier0.umulHi_64_64x64(s2, M_U64_DIV_1E8), S_U64_DIV_1E8_HI);
        const r1 = s2 -% q1 *% DIVISOR_1E8;
        const s1: i64 = @bitCast((@as(u64, @bitCast(r1)) << 32) | @as(u64, @bitCast(lo & mask32)));
        const q0 = ushr_64_64(tier0.umulHi_64_64x64(s1, M_U64_DIV_1E8), S_U64_DIV_1E8_HI);
        const r0 = s1 -% q0 *% DIVISOR_1E8;

        // q1<<32 may exceed the signed range: assemble via the u64 bit pattern.
        lo = @bitCast((@as(u64, @bitCast(q1)) << 32) +% @as(u64, @bitCast(q0)));
        hi = q2;
        render8DigitsBeforeIndex(r0, ascii, ich);
        ich -= 8;
        remainingDigitCount -= 8;
    }
    while (remainingDigitCount >= 8) {
        const q = ushr_64_64(tier0.umulHi_64_64x64(lo, M_U64_DIV_1E8), S_U64_DIV_1E8_HI);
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
    const abcd = ushr_64_64(tier0.umulHi_64_64x64(dw, M_U64_DIV_1E4), S_U64_DIV_1E4_HI);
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

    ascii[@intCast(offMaxx - 8)] = @as(u8, @intCast(a)) + ac.ascii_0;
    ascii[@intCast(offMaxx - 7)] = @as(u8, @intCast(b)) + ac.ascii_0;
    ascii[@intCast(offMaxx - 6)] = @as(u8, @intCast(c)) + ac.ascii_0;
    ascii[@intCast(offMaxx - 5)] = @as(u8, @intCast(d)) + ac.ascii_0;
    ascii[@intCast(offMaxx - 4)] = @as(u8, @intCast(e)) + ac.ascii_0;
    ascii[@intCast(offMaxx - 3)] = @as(u8, @intCast(f)) + ac.ascii_0;
    ascii[@intCast(offMaxx - 2)] = @as(u8, @intCast(g)) + ac.ascii_0;
    ascii[@intCast(offMaxx - 1)] = @as(u8, @intCast(h)) + ac.ascii_0;
}

pub fn renderTailDigitsBeforeIndex(renderDigitCount: i64, value: i64, ascii: []u8, offMaxx: i64) void {
    var t = value;
    var remainingDigitCount = renderDigitCount;
    var ib = offMaxx;

    while (remainingDigitCount >= 4) {
        const t0 = ushr_64_64(tier0.umulHi_64_64x64(t, M_U64_DIV_1E4), S_U64_DIV_1E4_HI);
        const abcd = t -% t0 *% 10000;
        t = t0;
        const ab = ushr_64_64(abcd *% M_U32_DIV_1E2, S_U32_DIV_1E2);
        const cd = abcd -% ab *% 100;
        const a = ushr_64_64(ab *% M_U32_DIV_1E1, S_U32_DIV_1E1);
        const b = ab -% a *% 10;
        const c = ushr_64_64(cd *% M_U32_DIV_1E1, S_U32_DIV_1E1);
        const d = cd -% c *% 10;
        ascii[@intCast(ib - 4)] = @as(u8, @intCast(a)) + ac.ascii_0;
        ascii[@intCast(ib - 3)] = @as(u8, @intCast(b)) + ac.ascii_0;
        ascii[@intCast(ib - 2)] = @as(u8, @intCast(c)) + ac.ascii_0;
        ascii[@intCast(ib - 1)] = @as(u8, @intCast(d)) + ac.ascii_0;
        ib -= 4;
        remainingDigitCount -= 4;
    }
    while (remainingDigitCount > 0) {
        const divTen = ushr_64_64(t *% 0xCCCCCCCD, 35);
        const digit = t -% divTen *% 10;
        ib -= 1;
        ascii[@intCast(ib)] = @as(u8, @intCast(digit)) + ac.ascii_0;
        t = divTen;
        remainingDigitCount -= 1;
    }
}
