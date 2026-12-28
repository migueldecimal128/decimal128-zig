// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Corpus validation for the decimal64 (DPD) decoder `d128_from_dpd64` against the
// Cowlishaw telco benchmark data in the shared `decimal128-resources` submodule.
// The telco inputs ship the same sequence of call durations in three encodings;
// two of them cross-check the DPD decoder end to end:
//   telco.testb / expon180.1e6b   big-endian u64 — the plain INTEGER duration
//   telco.testr / expon180.1e6r   decimal64 in DPD — the same value, dpd64-encoded
// Each 8-byte record in `.testr` decodes (via `d128_from_dpd64`) to a decimal
// whose value must equal the integer in the matching `.testb` record. The telco
// durations are canonical small integers (exponent 0), so the expected D128 is
// `decimalFNZ(false, 0, duration, 0)` (or zero) and the check is bitwise.
// Files are 8 * N bytes plus (for the 10-record smoke set) a trailing 0x0a byte
// that is not a full record; the read loop advances only on complete records.

const std = @import("std");
const t = std.testing;
const s = @import("support.zig");
const d = @import("../core/d128.zig");
const d128_from_dpd64 = @import("../core/d128_codec_dpd.zig").d128_from_dpd64;

/// Decode every dpd64 record in `<stem>r` and assert it matches the integer
/// duration in the matching `<stem>b` record. Returns the record count checked,
/// or null if the files are absent (the large corpus is not guaranteed present
/// in every checkout).
fn crossCheck(comptime stem: []const u8) !?usize {
    const a = t.allocator;
    const dpd = s.readResource(a, "resources/telco/" ++ stem ++ "r") catch return null;
    defer a.free(dpd);
    const bin = s.readResource(a, "resources/telco/" ++ stem ++ "b") catch return null;
    defer a.free(bin);
    const records = @min(dpd.len, bin.len) / 8;
    try t.expect(records > 0);
    var i: usize = 0;
    while (i < records) : (i += 1) {
        const dpd_word = std.mem.readInt(u64, dpd[i * 8 ..][0..8], .big);
        const duration = std.mem.readInt(u64, bin[i * 8 ..][0..8], .big);
        const expected = if (duration == 0) d.d128_zero(false, 0) else d.decimalFNZ_64x64(false, 0, @bitCast(duration), 0);
        t.expect(d.d128_bitwiseEQ(d128_from_dpd64(@bitCast(dpd_word)), expected)) catch |e| {
            std.debug.print("record {d} of {s}: dpd64 {x} decoded != integer {d}\n", .{ i, stem, dpd_word, duration });
            return e;
        };
    }
    return records;
}

// Ten-number smoke set (durations 308, 76, 68, 323, 82, 329, 14, 101, 522, 50).
test "telcoSmoke" {
    try t.expectEqual(@as(?usize, 10), try crossCheck("telco.test"));
}

// One-million-number corpus (exponential distribution, mean 180, max 2641).
test "telcoOneMillion" {
    if (try crossCheck("expon180.1e6")) |n| try t.expectEqual(@as(usize, 1_000_000), n);
}
