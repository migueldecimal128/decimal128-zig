// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Rosetta — proof that the native dialect runs through the same dispatch +
// reconcile core as the three corpora: a handful of arithmetic and predicate
// lines, through the single-line and inline-bulk paths.

const std = @import("std");
const t = std.testing;
const parsers = @import("../core/rosetta/parsers.zig");
const dispatch = @import("../core/rosetta/dispatch.zig");
const Case = @import("../core/rosetta/case.zig").Case;

/// Native lines given inline, through the core dispatch: every line must pass.
fn nativeLines(lines: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var list = std.ArrayList(Case).empty;
    parsers.parseNative(a, try std.mem.join(a, "\n", lines), "inline", &list);
    var out = dispatch.Outcome{};
    for (list.items) |*c| dispatch.runCase(a, c, &out);
    for (out.failures.items) |f| std.debug.print("{s}\n", .{f});
    try t.expectEqual(@as(usize, 0), out.failed);
    try t.expectEqual(lines.len, out.passed);
}

// Single-case path — one line, full verdict on failure.
test "assertOneArithmetic" {
    try nativeLines(&.{"d128_add_ctx TIES_TO_EVEN 1.5 2.5 -> 4.0"});
    try nativeLines(&.{"d128_divide_ctx TIES_TO_EVEN 1 3 -> 0.3333333333333333333333333333333333 x"});
}

test "assertOnePredicate" {
    try nativeLines(&.{"d128_isLess_ctx TIES_TO_EVEN -Inf 0 -> 1"});
}

// Inline-bulk path — arithmetic across all four rounding-relevant ops.
test "inlineArithmetic" {
    try nativeLines(&.{
        "d128_add_ctx TIES_TO_EVEN 1 2 -> 3",
        "d128_subtract_ctx TIES_TO_EVEN 5 2 -> 3",
        "d128_multiply_ctx TIES_TO_EVEN 1.5 2 -> 3.0",
        "d128_divide_ctx TIES_TO_EVEN 1 4 -> 0.25",
        "d128_fma_ctx TIES_TO_EVEN 2 3 4 -> 10",
        "d128_sqrt_ctx TIES_TO_EVEN 4 -> 2",
    });
}

// Inline-bulk path — predicates and compares return Bool/Comparison754/Int.
test "inlinePredicates" {
    try nativeLines(&.{
        "d128_isNaN TIES_TO_EVEN NaN -> 1",
        "d128_isNaN TIES_TO_EVEN 1 -> 0",
        "d128_isInf TIES_TO_EVEN Inf -> 1",
        "d128_isZero TIES_TO_EVEN 0 -> 1",
        "d128_isSigned TIES_TO_EVEN -1 -> 1",
        "d128_isLess_ctx TIES_TO_EVEN 1 2 -> 1",
        "d128_isGreater_ctx TIES_TO_EVEN 1 2 -> 0",
        "d128_isEqual_ctx TIES_TO_EVEN 1.0 1 -> 1",
        "d128_compare_ctx TIES_TO_EVEN 1 2 -> -1",
        "d128_compare_ctx TIES_TO_EVEN 2 2 -> 0",
        "d128_compareTotal TIES_TO_EVEN 1 2 -> -1",
    });
}
