//! Floor square root of a U320, for U320Sqrt (which nothing in the library uses now; the
//! D48 sqrt did): Newton from above, s <- (s + r/s) / 2 with the 320/160 MG divide,
//! until s stops decreasing (about three divides for 95-96-digit radicands). The floor root is unique, so the result is the same in every
//! port whatever the start.
//!
//! In Zig: the start (>= the root) comes from an f64 sqrt of the top 62-63 bits;
//! radicands of at most 128 bits take std.math.sqrt on u128 (exact).

const std = @import("std");
const u320m = @import("u320.zig");
const U192 = u320m.U192;
const U320 = u320m.U320;
const divmg = @import("u320_div_mg.zig");

const ROOT_MAX: u320 = (1 << 160) - 1; // the largest possible root of a u320

/// floor(sqrt(r)); the root of a U320 is < 2^160, returned as a U192.
pub fn isqrt_320(r: U320) U192 {
    const bits = u320m.bitLen_int_320(r);
    if (bits <= 128) {
        return U192{ .v = std.math.sqrt(@as(u128, @truncate(r.v))) };
    }
    // Top 62-63 bits with an even shift, so sqrt(r) ~ sqrt(t)·2^(shift/2).
    const shift = (bits - 62) & ~@as(i64, 1);
    const t: u64 = @truncate(u320m.shr_320_320(r, shift).v);
    const f = @sqrt(@as(f64, @floatFromInt(t))); // < 2^32, relative error < 2^-52
    // sqrt(r) < sqrt(t + 1)·2^(shift/2); scale f by 2^20 and pad so the start is
    // never below the root (Newton from above needs that).
    const half = shift >> 1; // >= 33
    const start: u64 = @intFromFloat(f * 1048576.0); // < 2^52
    var x: U320 = u320m.shl_320_320(U320{ .v = start + 4 }, half - 20);
    // Near 2^320 the padded start can reach 2^160; the root is below it, so the
    // largest 160-bit value is still a start from above (and a valid divisor).
    if (u320m.bitLen_int_320(x) > 160) {
        x = U320{ .v = ROOT_MAX };
    }
    while (true) {
        const q = divmg.divRem_320_160_mg(r, x.toU192()).quot();
        const y = u320m.shr_320_320(u320m.add_320_320x320(x, q), 1);
        if (!u320m.isLt_bool_320x320(y, x)) {
            break;
        }
        x = y;
    }
    return x.toU192();
}
