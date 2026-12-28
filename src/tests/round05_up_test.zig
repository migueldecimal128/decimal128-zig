// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! round05Up_fromTowardZero: the last-digit fix that turns a toward-zero result
//! into the round-05up result.

const std = @import("std");
const t = std.testing;
const d = @import("../core/d128.zig");
const D128 = d.D128;
const arith = @import("../primitive/u128_arith.zig");
const round05Up = @import("../core/round05_up.zig");

const DigitCase = struct {
    coeff: i64,
    sign: bool,
    inexact: bool,
    expected_up: bool,
};

// The toward-zero result gains one unit only when it is inexact and its last
// digit is 0 or 5, either sign.
const digit_cases = [_]DigitCase{
    .{ .coeff = 0, .sign = false, .inexact = true, .expected_up = true },
    .{ .coeff = 5, .sign = true, .inexact = true, .expected_up = true },
    .{ .coeff = 10, .sign = true, .inexact = true, .expected_up = true },
    .{ .coeff = 15, .sign = false, .inexact = true, .expected_up = true },
    .{ .coeff = 1, .sign = false, .inexact = true, .expected_up = false },
    .{ .coeff = 4, .sign = true, .inexact = true, .expected_up = false },
    .{ .coeff = 6, .sign = false, .inexact = true, .expected_up = false },
    .{ .coeff = 9, .sign = true, .inexact = true, .expected_up = false },
    .{ .coeff = 0, .sign = false, .inexact = false, .expected_up = false },
    .{ .coeff = 5, .sign = true, .inexact = false, .expected_up = false },
    .{ .coeff = 10, .sign = true, .inexact = false, .expected_up = false },
    .{ .coeff = 15, .sign = false, .inexact = false, .expected_up = false },
    .{ .coeff = 1, .sign = false, .inexact = false, .expected_up = false },
    .{ .coeff = 4, .sign = true, .inexact = false, .expected_up = false },
    .{ .coeff = 6, .sign = false, .inexact = false, .expected_up = false },
    .{ .coeff = 9, .sign = true, .inexact = false, .expected_up = false },
};

test "round05UpLastDigit" {
    for (digit_cases) |tc| {
        const x = D128.from_sign_qexp_coeff(tc.sign, -3, arith.fromLoHi_128_64x64(tc.coeff, 0));
        const got = round05Up.round05Up_fromTowardZero(x, tc.inexact);
        const expected = tc.coeff + @as(i64, @intFromBool(tc.expected_up));
        const e = D128.from_sign_qexp_coeff(tc.sign, -3, arith.fromLoHi_128_64x64(expected, 0));
        t.expect(d.d128_bitwiseEQ(got, e)) catch |err| {
            std.debug.print("coeff:{d} sign:{} inexact:{}\n", .{ tc.coeff, tc.sign, tc.inexact });
            return err;
        };
    }
}

const WideCase = struct {
    dw0: i64,
    dw1: i64,
    multiple_of_5: bool,
};

// The last-digit test reads the whole coefficient (dw1:dw0), not just its low
// word: 2^64 = 1 (mod 5), so the high word changes the answer.
const wide_cases = [_]WideCase{
    .{ .dw0 = @bitCast(@as(u64, 0x0)), .dw1 = @bitCast(@as(u64, 0x1)), .multiple_of_5 = false }, // 2^64
    .{ .dw0 = @bitCast(@as(u64, 0x4)), .dw1 = @bitCast(@as(u64, 0x1)), .multiple_of_5 = true }, // 2^64 + 4
    .{ .dw0 = @bitCast(@as(u64, 0xFFFF_FFFF_FFFF_FFFF)), .dw1 = @bitCast(@as(u64, 0x0)), .multiple_of_5 = true }, // 2^64 - 1
    .{ .dw0 = @bitCast(@as(u64, 0x5)), .dw1 = @bitCast(@as(u64, 0x3)), .multiple_of_5 = false }, // 3*2^64 + 5
    .{ .dw0 = @bitCast(@as(u64, 0x2)), .dw1 = @bitCast(@as(u64, 0x3)), .multiple_of_5 = true }, // 3*2^64 + 2
    .{ .dw0 = @bitCast(@as(u64, 0x35C9_ADC5_DEA0_0000)), .dw1 = @bitCast(@as(u64, 0x36)), .multiple_of_5 = true }, // 10^21
    .{ .dw0 = @bitCast(@as(u64, 0x35C9_ADC5_DEA0_0001)), .dw1 = @bitCast(@as(u64, 0x36)), .multiple_of_5 = false }, // 10^21 + 1
    .{ .dw0 = @bitCast(@as(u64, 0x378D_8E63_FFFF_FFFB)), .dw1 = @bitCast(@as(u64, 0x1_ED09_BEAD_87C0)), .multiple_of_5 = true }, // 10^34 - 5
    .{ .dw0 = @bitCast(@as(u64, 0x378D_8E63_FFFF_FFFF)), .dw1 = @bitCast(@as(u64, 0x1_ED09_BEAD_87C0)), .multiple_of_5 = false }, // 10^34 - 1
};

test "round05UpWideCoefficient" {
    for (wide_cases) |tc| {
        const c = arith.fromLoHi_128_64x64(tc.dw0, tc.dw1);
        const x = D128.from_sign_qexp_coeff(false, 0, c);
        const got = round05Up.round05Up_fromTowardZero(x, true);
        const e = if (tc.multiple_of_5) arith.add_128_128x128(c.dw0(), c.dw1(), 1, 0) else c;
        t.expect(d.d128_bitwiseEQ(got, D128.from_sign_qexp_coeff(false, 0, e))) catch |err| {
            std.debug.print("dw1:{d} dw0:{d}\n", .{ tc.dw1, tc.dw0 });
            return err;
        };
    }
}

// Non-finite results pass through, even when inexact.
test "round05UpNonFinite" {
    try t.expect(d.d128_bitwiseEQ(round05Up.round05Up_fromTowardZero(d.D128_POS_INFINITY, true), d.D128_POS_INFINITY));
    try t.expect(d.d128_bitwiseEQ(round05Up.round05Up_fromTowardZero(d.D128_QNAN0, true), d.D128_QNAN0));
}
