// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The neutral Rosetta case model shared by the corpus parsers, plus the flag-
//! string canonicalizer and the test-vector hex decoders. Ported from the Rust
//! value-return-arm harness (case.rs + the codec hex parsers). Test-only code,
//! written in idiomatic Zig (allocator-backed).

const std = @import("std");
const Round = @import("../round.zig").Round;
const U128 = @import("../../primitive/u128.zig").U128;

/// Cairo: the Cairo University decimal128 vectors — fptest syntax with `h>`
/// (ties-to-away) and the `*+`/`*-`/`V` operators, cohort-exact, no trap column
/// and no `#` result; reconciled strictly (bitwise value, every flag including
/// `u`). CairoVectorsWorkOrder.md C-3, C-6, D-2.
pub const Source = enum { Dectest, Fptest, Intel, Native, Cairo };

pub const Case = struct {
    source: Source,
    text: []const u8,
    /// The corpus operator token (dectest lower-cased; native: the canonical op
    /// name), the key runner.exclude names.
    token: []const u8,
    operation: []const u8,
    operands: []const []const u8,
    result: []const u8,
    expected_flags: []const u8, // canonical xuozi
    rounding: Round,
    traps: []const u8,
};

/// Canonical `xuozi`-ordered flag string from a raw exception-letter string.
/// Allocates into `a`.
pub fn flag_letters_canonical(a: std.mem.Allocator, letters: []const u8) []const u8 {
    var x = false;
    var u = false;
    var o = false;
    var z = false;
    var i = false;
    for (letters) |ch| {
        switch (ch) {
            'x' => x = true,
            'u' => u = true,
            'o' => o = true,
            'z' => z = true,
            'i' => i = true,
            else => {},
        }
    }
    var buf: [5]u8 = undefined;
    var n: usize = 0;
    if (x) {
        buf[n] = 'x';
        n += 1;
    }
    if (u) {
        buf[n] = 'u';
        n += 1;
    }
    if (o) {
        buf[n] = 'o';
        n += 1;
    }
    if (z) {
        buf[n] = 'z';
        n += 1;
    }
    if (i) {
        buf[n] = 'i';
        n += 1;
    }
    return a.dupe(u8, buf[0..n]) catch @panic("oom");
}

// MARK: - Test-vector hex decoders

fn hexNib(ch: u8) ?u64 {
    if (ch >= '0' and ch <= '9') return ch - '0';
    if (ch >= 'A' and ch <= 'F') return ch - 'A' + 10;
    if (ch >= 'a' and ch <= 'f') return ch - 'a' + 10;
    return null;
}

fn parseHex16(chars: []const u8, off: usize) ?i64 {
    var dw: u64 = 0;
    var i: usize = 0;
    while (i < 16) : (i += 1) {
        const nib = hexNib(chars[off + i]) orelse return null;
        dw = (dw << 4) | nib;
    }
    return @bitCast(dw);
}

/// A decimal64 test word: a 16-hex bid64/dpd64 pattern, optionally bracketed
/// ("[XXXXXXXXXXXXXXXX]"). Parsed op-specifically for from_bid64/from_dpd64 —
/// NOT via the generic 32-hex bid128/#dpd128 operand decoders. Returns the raw
/// 64-bit pattern as i64 (mirrors the C harness `decode64Hex`).
pub fn decimal64Hex(s: []const u8) ?i64 {
    const off: usize = if (s.len > 0 and s[0] == '[') 1 else 0;
    if (s.len < off + 16) return null;
    return parseHex16(s, off);
}

/// Intel BID test-vector hex: `[hi,lo]` (35 chars) or `[hex32]` (34 chars).
pub fn bid128ParseIntelHex(s: []const u8) ?U128 {
    const n = s.len;
    if (n != 34 and n != 35) return null;
    if (s[0] != '[' or s[n - 1] != ']') return null;
    var hi_start: usize = 1;
    var lo_start: usize = 17;
    if (n == 35) {
        if (s[17] != ',') return null;
        hi_start = 1;
        lo_start = 18;
    }
    const hi = parseHex16(s, hi_start) orelse return null;
    const lo = parseHex16(s, lo_start) orelse return null;
    return fromLoHi(lo, hi);
}

/// IBM dectest DPD hex: `#` + 32 hex digits.
pub fn dpd128ParseDecTestHex(s: []const u8) ?U128 {
    if (s.len != 33) return null;
    if (s[0] != '#') return null;
    const hi = parseHex16(s, 1) orelse return null;
    const lo = parseHex16(s, 17) orelse return null;
    return fromLoHi(lo, hi);
}

/// IBM dectest decimal64 DPD hex: `#` + 16 hex digits; null on malformed input.
pub fn dpd64ParseDecTestHex(s: []const u8) ?u64 {
    if (s.len != 17) return null;
    if (s[0] != '#') return null;
    const bits = parseHex16(s, 1) orelse return null;
    return @bitCast(bits);
}

inline fn fromLoHi(lo: i64, hi: i64) U128 {
    return U128{ .v = (@as(u128, @as(u64, @bitCast(hi))) << 64) | @as(u128, @as(u64, @bitCast(lo))) };
}
