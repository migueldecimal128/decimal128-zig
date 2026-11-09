//! TEMPORARY (D48ZigWorkOrder.md Phase 1 → deleted in Phase 2). The D48
//! prototype core still works on bare native `u320`; this file gives it the
//! prototype's old helper names and result shapes, forwarding to the new
//! U192/U320 primitives, so the `-Dwide=d48` gate (the four D48 Rosetta files
//! and the gap-line test) runs the new kernels before the core moves over.

const std = @import("std");
const verify = @import("../verify.zig").verify;
const Residue = @import("../primitive/residue.zig").Residue;
const u320m = @import("../primitive/u320.zig");
const U192 = u320m.U192;
const U320 = u320m.U320;
const mulm = @import("../primitive/u320_mul.zig");
const pow10m = @import("../primitive/u320_pow10.zig");
const recip = @import("../primitive/div_pow10_recipmul320.zig");
const divmg = @import("../primitive/u320_div_mg.zig");
const isqrtm = @import("../primitive/u320_isqrt.zig");
const tables = @import("../primitive/primitive_tables.zig");

pub const POW10_320_MAX: i64 = 96;

/// 10^k, 0 <= k <= 96, as a whole native value, read at its width.
pub inline fn pow10_320(k: i64) u320 {
    verify((k >= 0) and (k <= 96), "");
    if (k <= 38) return tables.pow10U128(k).v;
    if (k <= 77) {
        const i = k - 39;
        return (@as(u320, @as(u64, @bitCast(tables.pow10_256_dw3(i)))) << 192) |
            (@as(u320, @as(u64, @bitCast(tables.pow10_256_dw2(i)))) << 128) |
            (@as(u320, @as(u64, @bitCast(tables.pow10_256_dw1(i)))) << 64) |
            @as(u320, @as(u64, @bitCast(tables.pow10_256_dw0(i))));
    }
    return tables.pow10U320(k - 78);
}

pub inline fn digitLen_320(x: u320) i64 {
    return pow10m.digitLen_320(U320{ .v = x });
}

pub inline fn residueFromRemainderDivisor_320(rem: u320, divisor: u320) Residue {
    return pow10m.residueFromRemainderDivisor_320(U320{ .v = rem }, U320{ .v = divisor });
}

pub const Quot320Residue = struct { quot: u320, residue: Residue };

inline fn old(r: @import("../primitive/quot320_residue.zig").Quot320Residue) Quot320Residue {
    return .{ .quot = r.quot().v, .residue = r.residue };
}

pub inline fn divPow10_q320res(x: u320, k: i64) Quot320Residue {
    return old(recip.divPow10_q320res(U320{ .v = x }, k));
}

pub inline fn divPow10_checked_q320res(x: u320, k: i64) Quot320Residue {
    return old(recip.divPow10_checked_q320res(U320{ .v = x }, k));
}

pub inline fn divPow10_q320res_320_recipmul(x: u320, k: i64) Quot320Residue {
    return old(recip.divPow10_q320res_320_recipmul(U320{ .v = x }, k));
}

/// Native-division form, the bounds test's oracle.
pub fn divPow10_q320res_native(x: u320, k: i64) Quot320Residue {
    const p = pow10_320(k);
    return .{ .quot = x / p, .residue = residueFromRemainderDivisor_320(x % p, p) };
}

pub inline fn mulPow10_320(x: u320, k: i64) u320 {
    return mulm.mulPow10_320(U320{ .v = x }, k).v;
}

pub const Quot320Rem160 = struct { quot: u320, rem: u160 };

pub inline fn divRem_320_160_mg(x: u320, y: u160) Quot320Rem160 {
    const r = divmg.divRem_320_160_mg(U320{ .v = x }, U192{ .v = y });
    return .{ .quot = r.quot().v, .rem = @intCast(r.rem().v) };
}

pub inline fn isqrt_320(r: u320) u160 {
    return @intCast(isqrtm.isqrt_320(U320{ .v = r }).v);
}
