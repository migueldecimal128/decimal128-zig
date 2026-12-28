// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");

test "loadDqAdd" {
    const text = try s.readResource(t.allocator, "resources/rosetta/dectest/dqAdd.decTest");
    defer t.allocator.free(text);
    try t.expect(text.len > 0);
    try t.expect(std.mem.indexOf(u8, text, "dqadd") != null);
}
