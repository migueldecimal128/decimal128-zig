//! U320 multiplies, for the other U320 primitives (nothing else in the library uses
//! them now; the D48 domain did). In every port but Zig, each product is written
//! out as 64x64 -> 128 limb products in comba (column) order into an accumulator wide
//! enough that a column sum never loses a carry -- the shape of mul512_256x256
//! (DivPow10RecipMul256).
//!
//! In Zig: native products; LLVM expands each into 64x64 limb multiplies and drops the
//! ones whose zero-extended limbs are known zero. The overflow check is verify (the
//! products are contracted to fit).

const std = @import("std");
const verify = @import("../verify.zig").verify;
const u320m = @import("u320.zig");
const U192 = u320m.U192;
const U320 = u320m.U320;
const tables = @import("primitive_tables.zig");

/// x * y for two 48-digit coefficients (each < 2^160, so the product is < 2^320):
/// the 3x3 comba, nine limb products.
pub inline fn mul_320_192x192(x: U192, y: U192) U320 {
    const r = @mulWithOverflow(@as(u320, x.v), @as(u320, y.v));
    verify(r[1] == 0, "mul_320_192x192 overflow");
    return U320{ .v = r[0] };
}

pub const Wide640 = struct { lo: U320, hi: U320 };

/// The full 640-bit product x * y as (lo, hi) halves: the 5x5 comba, 25 limb
/// products. The recipmul divPow10 kernel's reciprocal multiply.
pub fn mulWide_640_320x320(x: U320, y: U320) Wide640 {
    const p: u640 = @as(u640, x.v) * @as(u640, y.v);
    return .{ .lo = U320{ .v = @truncate(p) }, .hi = U320{ .v = @truncate(p >> 320) } };
}

// MARK: - Width-aware multiply by 10^k (Z-3)

/// x * 10^k, 0 <= k <= 96; the product must fit 320 bits.
///
/// 10^k is read at its own width, never built as a five-limb value: 1 limb for
/// k <= 19 (10^19 < 2^64), 2 for k <= 38 (region A), 3 for k <= 57 (10^57 <
/// 2^192; region B's top dword is zero), 4 for k <= 77 (region B), 5 for
/// 78..96 (region C). Only x's nonzero limbs take part, so a three-limb 48-digit
/// coefficient times 10^k (k <= 19) costs three limb products, not fifteen.
/// Region B's zero low dword for k >= 64 is part of the value (2^64 divides
/// 10^k), not padding, and is not special-cased.
pub inline fn mulPow10_320(x: U320, k: i64) U320 {
    verify((k >= 0) and (k <= 96), "");
    if (k == 0) {
        return x;
    }
    if (k <= 19) {
        return mulTrunc_320(x, @as(u64, @bitCast(tables.pow10_128_dw0(k))));
    }
    if (k <= 38) {
        return mulTrunc_320(x, tables.pow10U128(k).v);
    }
    const i = k - 39;
    if (k <= 77) {
        const b: u256 = (@as(u256, @as(u64, @bitCast(tables.pow10_256_dw3(i)))) << 192) |
            (@as(u256, @as(u64, @bitCast(tables.pow10_256_dw2(i)))) << 128) |
            (@as(u256, @as(u64, @bitCast(tables.pow10_256_dw1(i)))) << 64) |
            @as(u256, @as(u64, @bitCast(tables.pow10_256_dw0(i))));
        if (k <= 57) {
            return mulTrunc_320(x, @as(u192, @truncate(b)));
        }
        return mulTrunc_320(x, b);
    }
    return mulTrunc_320(x, tables.pow10U320(k - 78));
}

/// x * m for an mLen-limb m, the product known to fit 320 bits: operand-scanning
/// schoolbook over x's nonzero limbs and m's limbs only.
inline fn mulTrunc_320(x: U320, m: anytype) U320 {
    const r = @mulWithOverflow(x.v, @as(u320, m));
    verify(r[1] == 0, "mulPow10_320 overflow");
    return U320{ .v = r[0] };
}

/// x * y for a one-limb y; the product must fit 320 bits (exp's range
/// reduction n * ln10).
pub inline fn mul_320_320x64(x: U320, y: i64) U320 {
    return mulTrunc_320(x, @as(u64, @bitCast(y)));
}
