// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// The `quantize` `_rnd` rung, through the public wrapper: `Rounding.quantized`
// carries a rounding direction with NO flag sink, and agrees with the
// `DecimalContext.quantized` (flag-bearing) rung fed the same direction.

const std = @import("std");
const t = std.testing;
const w = @import("../wrapper/decimal128.zig");
const Decimal128 = w.Decimal128;
const DecimalContext = w.DecimalContext;
const Rounding = w.Rounding;

fn p(text: []const u8) Decimal128 {
    return Decimal128.parse(text).?;
}

test "roundingQuantizeHonorsDirection" {
    const x = p("2.175");
    const q = p("0.01");
    // toward-zero truncates, ties-even rounds — direction is load-bearing.
    try t.expect(Rounding.towardZero.quantized(x, q).isEqual(p("2.17")));
    try t.expect(Rounding.tiesToEven.quantized(x, q).isEqual(p("2.18")));
    // bare instance method is the ties-even form.
    try t.expect(x.quantized(q).isEqual(p("2.18")));
}

test "rndAgreesWithCtx" {
    const x = p("2.175");
    const q = p("0.01");
    for ([_]Rounding{ .towardZero, .tiesToEven, .towardPositive, .towardNegative, .tiesToAway }) |r| {
        var ctx = DecimalContext.init(r);
        try t.expect(r.quantized(x, q).isEqual(ctx.quantized(x, q)));
    }
}
