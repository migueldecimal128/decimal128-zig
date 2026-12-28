// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// The NaN-payload getter. d128_nanPayload returns a 128-bit payload, not an
// (op, operands, result) tuple, so it stays bespoke — the predicate assertions
// are native cases (nonfinite.txt), and payload round-tripping through
// formatting is covered by nanpayload.txt / printnan.txt.

const std = @import("std");
const t = std.testing;
const d = @import("../core/d128.zig");

test "payloadGetter" {
    try t.expectEqual(@as(u128, 0), d.d128_nanPayload(d.d128_infinity(false)).v);
    try t.expectEqual(@as(u128, 1234), d.d128_nanPayload(d.d128_nan_64x64(false, true, 1234, 0)).v);
    try t.expectEqual(@as(u128, 999), d.d128_nanPayload(d.d128_nan_64x64(true, false, 999, 0)).v);
}
