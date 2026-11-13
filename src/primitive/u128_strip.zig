//! Strips up to maxToStrip trailing zero decimal digits from c (D18, D20). Bulk
//! removal goes through the exact-remainder Barrett pow10 unit in chunks of
//! BARRETT_POW10_MAX; a nonzero remainder ends the bulk phase and a dword tail
//! helper finishes the job. Precondition: c is nonzero.

const std = @import("std");
const Stripped128StripCount = @import("stripped128_strip_count.zig").Stripped128StripCount;
const barrett = @import("div_pow10_barrett.zig");
const mulPow10_128_128 = @import("mul_pow10.zig").mulPow10_128_128;
const add_128_128x128 = @import("u128_arith.zig").add_128_128x128;
const tables = @import("primitive_tables.zig");
const verify = @import("../verify.zig").verify;

// dw0's trailing-zero count, with ctz(0) == 64 (matching Swift's
// trailingZeroBitCount). @ctz on a u64 zero returns the bit width, 64.
inline fn ctz64(v: u64) i64 {
    return @ctz(v);
}

const StripTail = struct { t: u64, ntzd: i64 };

pub fn strip_s128sc_128(cDw0: i64, cDw1: i64, maxToStrip: i64) Stripped128StripCount {
    verify((cDw0 | cDw1) != 0, "");
    var s0 = cDw0;
    var s1 = cDw1;
    var remaining = maxToStrip;
    var stripCount128: i64 = 0;

    while (true) {
        const ntzBits = ctz64(@bitCast(s0));
        if ((ntzBits == 0) or (remaining == 0)) {
            return Stripped128StripCount.new(s0, s1, stripCount128);
        }
        var chunk = if (ntzBits < remaining) ntzBits else remaining;
        if (chunk > tables.BARRETT_POW10_MAX) {
            chunk = tables.BARRETT_POW10_MAX;
        }
        const qr = barrett.divPow10_q128r64_128_barrett(s0, s1, chunk);
        const rem: u64 = @bitCast(qr.remDw0);
        if (rem != 0) {
            const tail = u64StripTrailingZeroDigits(rem, remaining);
            const scaled = mulPow10_128_128(qr.quotDw0, qr.quotDw1, chunk - tail.ntzd);
            const stripped = add_128_128x128(scaled.dw0(), scaled.dw1(), @bitCast(tail.t), 0);
            return Stripped128StripCount.new(stripped.dw0(), stripped.dw1(), stripCount128 + tail.ntzd);
        }
        s0 = qr.quotDw0;
        s1 = qr.quotDw1;
        stripCount128 += chunk;
        remaining -= chunk;
    }
}

// Strips trailing zero digits from a single dword (< 10^14), descending by powers
// of two.
fn u64StripTrailingZeroDigits(dw: u64, maxToStrip: i64) StripTail {
    verify(dw != 0, "");
    verify(dw < @as(u64, @bitCast(tables.pow10_128_dw0(14))), ""); // 10^14 fits in 64 bits
    var t = dw;
    var ntzBits = ctz64(t);
    var limit = maxToStrip;
    var ntzd: i64 = 0;

    if ((ntzBits >= 8) and (limit >= 8) and (t >= 100000000) and (t % 100000000 == 0)) {
        t /= 100000000;
        ntzBits = ctz64(t);
        limit -= 8;
        ntzd += 8;
    }
    if ((ntzBits >= 4) and (limit >= 4) and (t >= 10000) and (t % 10000 == 0)) {
        t /= 10000;
        ntzBits = ctz64(t);
        limit -= 4;
        ntzd += 4;
    }
    if ((ntzBits >= 2) and (limit >= 2) and (t >= 100) and (t % 100 == 0)) {
        t /= 100;
        ntzBits = ctz64(t);
        limit -= 2;
        ntzd += 2;
    }
    if ((ntzBits >= 1) and (limit >= 1) and (t >= 10) and (t % 10 == 0)) {
        t /= 10;
        ntzd += 1;
    }
    return StripTail{ .t = t, .ntzd = ntzd };
}

const expectEqual = std.testing.expectEqual;

fn checkStrip(x: u128, maxToStrip: i64, want_stripped: u128, want_count: i64) !void {
    const r = strip_s128sc_128(
        @bitCast(@as(u64, @truncate(x))),
        @bitCast(@as(u64, @truncate(x >> 64))),
        maxToStrip,
    );
    const got = (@as(u128, @as(u64, @bitCast(r.strippedDw1))) << 64) | @as(u128, @as(u64, @bitCast(r.strippedDw0)));
    try expectEqual(want_stripped, got);
    try expectEqual(want_count, r.stripCount);
}

test "strip trailing zero digits" {
    try checkStrip(123000, 10, 123, 3);
    try checkStrip(1000000000000000000, 10, 100000000, 10); // capped at 10 strips
    try checkStrip(45, 5, 45, 0); // no trailing zeros
    try checkStrip(100000000000000000000000000000000000, 40, 1, 35); // 10^35
    try checkStrip(120, 1, 12, 1); // limit caps below available
}
