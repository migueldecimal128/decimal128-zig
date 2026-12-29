// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Exercises Decimal128's hash/isKeyEqual/HashContext and the canonical hash key
// they are built on: values equal under isEqual are key-equal and hash equal
// (cohort members, both zeros), every NaN is key-equal and hashes alike,
// d128_hash64 is a fixed function of the value, and the stripped key matches an
// independent reference across one- and two-word coefficients.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const d = @import("../core/d128.zig");
const hk = @import("../core/d128_hash_key.zig");
const HashKey = hk.HashKey;
const Decimal128 = @import("../wrapper/decimal128.zig").Decimal128;

fn w(text: []const u8) Decimal128 {
    return Decimal128.parse(text).?;
}

test "hashEqualValuesHashEqual" {
    const groups = [_][]const []const u8{
        &.{ "1", "1.0", "1.00", "100E-2", "0.1E1", "1000000000000000000000000000000000E-33" },
        &.{ "-1", "-1.000", "-10E-1" },
        &.{ "0", "-0", "0E+10", "-0.000", "0E-6176", "-0E+6111" },
        &.{ "Inf", "+Infinity" },
        &.{"-Inf"},
        &.{ "NaN", "-NaN", "sNaN", "NaN123", "-sNaN7" },
        &.{ "123456789012345678901234567890000", "12345678901234567890123456789E4", "1.2345678901234567890123456789E32" },
        &.{ "10000000000000000000", "1E19", "1.0000000000000000000E19" },
        &.{"18446744073709551615"},
        &.{ "18446744073709551620", "1844674407370955162E1" },
        &.{"9999999999999999999999999999999999"},
        &.{ "9999999999999999999999999999999990", "999999999999999999999999999999999E1" },
        &.{ "5E6144", "50E6143", "5000000000000000000000000000000000E6111" },
        &.{"1E-6176"},
    };
    var keys: [groups.len]HashKey = undefined;
    for (groups, 0..) |g, gi| {
        const first = w(g[0]);
        const k0 = hk.d128_hashKey(s.dec(g[0]));
        for (g[1..]) |text| {
            const x = w(text);
            if (!first.isNaN()) {
                try t.expect(first.isEqual(x)); // test premise
            }
            try t.expect(std.meta.eql(hk.d128_hashKey(s.dec(text)), k0));
            try t.expect(first.isKeyEqual(x));
            try t.expectEqual(first.hash(), x.hash());
        }
        for (keys[0..gi]) |k| {
            try t.expect(!std.meta.eql(k, k0));
        }
        keys[gi] = k0;
    }
}

test "hashKeyMatchesReference" {
    var r = s.SplitMix64{ .state = 20261128 };
    var mbuf: [34]u8 = undefined;
    var tbuf: [96]u8 = undefined;
    var obuf: [96]u8 = undefined;
    const zeroes = "0" ** 34;
    var i: usize = 0;
    while (i < 200_000) : (i += 1) {
        const n: usize = @intCast(1 + r.range(0, 33));
        const zeros: usize = @intCast(r.range(0, @as(i64, @intCast(34 - n))));
        mbuf[0] = '1' + @as(u8, @intCast(r.range(0, 8)));
        var j: usize = 1;
        while (j < n) : (j += 1) {
            mbuf[j] = if (j == n - 1) '1' + @as(u8, @intCast(r.range(0, 8))) else '0' + @as(u8, @intCast(r.range(0, 9)));
        }
        const m = mbuf[0..n];
        const exp = r.range(-6000, 5999);
        const neg = r.range(0, 1) == 1;
        const sign: []const u8 = if (neg) "-" else "";
        const text = try std.fmt.bufPrint(&tbuf, "{s}{s}{s}E{d}", .{ sign, m, zeroes[0..zeros], exp });
        const k = hk.d128_hashKey(s.dec(text));
        // The reference coefficient: `m` parsed as an integer, which has no
        // trailing zeros to strip.
        const ref = s.dec(m);
        const wantTag = if (neg) hk.HASHKEY_NEG else hk.HASHKEY_POS;
        const wantExp = exp + @as(i64, @intCast(zeros));
        if (!((k.coeffDw0 == ref.ubdLo64) and (k.coeffDw1 == d.d128_hi49(ref)) and (k.exp == wantExp) and (k.tag == wantTag))) {
            std.debug.print("{s}: key {any}, want coeff {s} exp {d}\n", .{ text, k, m, wantExp });
            return error.TestUnexpectedResult;
        }
        // A different member of the same cohort has the same key.
        if (n + zeros < 34) {
            const shift: usize = @intCast(1 + r.range(0, @as(i64, @intCast(34 - n - zeros - 1))));
            const other = try std.fmt.bufPrint(&obuf, "{s}{s}{s}E{d}", .{ sign, m, zeroes[0 .. zeros + shift], exp - @as(i64, @intCast(shift)) });
            if (!std.meta.eql(hk.d128_hashKey(s.dec(other)), k)) {
                std.debug.print("{s}: cohort member {s} has a different key\n", .{ text, other });
                return error.TestUnexpectedResult;
            }
        }
    }
}

test "hashDistinguishesSignAndExponent" {
    const pairs = [_][2][]const u8{ .{ "1", "-1" }, .{ "1", "10" }, .{ "Inf", "-Inf" }, .{ "Inf", "NaN" }, .{ "0", "NaN" }, .{ "1E-6176", "0" } };
    for (pairs) |p| {
        try t.expect(!std.meta.eql(hk.d128_hashKey(s.dec(p[0])), hk.d128_hashKey(s.dec(p[1]))));
        try t.expect(!w(p[0]).isKeyEqual(w(p[1])));
        try t.expect(w(p[0]).hash() != w(p[1]).hash());
    }
}

// d128_hash64 is unseeded: a fixed function of the value, the same in every run.
// The pinned values are decimal128-c's, so the ports hash alike.
test "hash64IsFixed" {
    const Pin = struct { text: []const u8, hash: u64 };
    const pins = [_]Pin{
        .{ .text = "1", .hash = 0x5AB6_3AD5_4535_5D6A },
        .{ .text = "-1", .hash = 0x65C1_4DD9_19AD_0E1F },
        .{ .text = "0", .hash = 0x0000_0000_0000_0000 },
        .{ .text = "Inf", .hash = 0x3ABF_2A20_6506_83E7 },
        .{ .text = "NaN", .hash = 0x4790_0468_A8F0_1875 },
        .{ .text = "9999999999999999999999999999999999E-6176", .hash = 0x6207_159F_CDB5_1949 },
    };
    for (pins) |p| {
        try t.expectEqual(p.hash, hk.d128_hash64(s.dec(p.text)));
    }
}

// d128_hash64 agrees with isEqual: cohort members, both zeros and every NaN hash
// alike; a few values that differ hash apart.
test "hash64AgreesWithEquality" {
    const groups = [_][]const []const u8{
        &.{ "1", "1.00", "100E-2" },
        &.{ "0", "-0", "0E+10" },
        &.{ "NaN", "-NaN", "sNaN", "NaN123" },
        &.{ "5E6144", "50E6143", "5000000000000000000000000000000000E6111" },
    };
    for (groups) |g| {
        const h0 = hk.d128_hash64(s.dec(g[0]));
        for (g[1..]) |text| {
            try t.expectEqual(h0, hk.d128_hash64(s.dec(text)));
        }
    }
    const pairs = [_][2][]const u8{
        .{ "1", "-1" },
        .{ "1", "10" },
        .{ "Inf", "-Inf" },
        .{ "0", "1E-6176" },
    };
    for (pairs) |p| {
        try t.expect(hk.d128_hash64(s.dec(p[0])) != hk.d128_hash64(s.dec(p[1])));
    }
}

// HashContext keys a std.HashMap by value: key equality is reflexive even for
// NaN, so the map finds a NaN again, while isEqual keeps IEEE semantics.
test "hashContextIsKeyEquality" {
    const nan = w("NaN");
    try t.expect(!nan.isEqual(nan));
    try t.expect(nan.isKeyEqual(nan));
    try t.expect(nan.isKeyEqual(w("-sNaN7")));
    var map = std.HashMap(Decimal128, void, Decimal128.HashContext, std.hash_map.default_max_load_percentage).init(t.allocator);
    defer map.deinit();
    try map.put(w("1.0"), {});
    try map.put(w("1.00"), {});
    try map.put(w("-0"), {});
    try map.put(nan, {});
    try map.put(w("sNaN"), {});
    try t.expectEqual(@as(u32, 3), map.count());
    try t.expect(map.contains(w("100E-2")));
    try t.expect(map.contains(w("0E+5")));
    try t.expect(map.contains(w("NaN")));
}
