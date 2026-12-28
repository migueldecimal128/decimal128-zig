// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! U256 -- a pure 256-bit arithmetic magnitude (PrimitiveLayer.md Section 4.2): four
//! signed i64 dwords, dw0 least significant (D23/D28). The field list (names, types,
//! order) is the uniform cross-platform surface.
//!
//! In Zig: a native u256 (D-Z2), confined behind a newtype that exposes the signed
//! dw0()..dw3() dword surface. Cheap ops (shift/add/sub/widening-mul) go native (D-Z9);
//! only the divide kernels are hand-tuned.

const std = @import("std");
const verify = @import("../verify.zig").verify;
const impossible = @import("../verify.zig").impossible;
const calc = @import("calc_bit_len_digit_len.zig");
const mulpow10 = @import("mul_pow10.zig");
const divrem64 = @import("u256_divrem64.zig");

inline fn u64c(dw: i64) u64 {
    return @bitCast(dw);
}
inline fn lo64(v: u256) i64 {
    return @bitCast(@as(u64, @truncate(v)));
}

pub const U256 = struct {
    v: u256,

    /// Canonical ascending-limb constructor (params named d0..d3 to avoid
    /// shadowing the dw0()..dw3() accessor methods).
    pub inline fn new(d0: i64, d1: i64, d2: i64, d3: i64) U256 {
        return U256{ .v = (@as(u256, u64c(d3)) << 192) | (@as(u256, u64c(d2)) << 128) |
            (@as(u256, u64c(d1)) << 64) | @as(u256, u64c(d0)) };
    }

    pub inline fn dw0(self: U256) i64 {
        return lo64(self.v);
    }
    pub inline fn dw1(self: U256) i64 {
        return lo64(self.v >> 64);
    }
    pub inline fn dw2(self: U256) i64 {
        return lo64(self.v >> 128);
    }
    pub inline fn dw3(self: U256) i64 {
        return lo64(self.v >> 192);
    }

    // u128 half views (Swift-local §3.4; reconstructed from the native value).
    pub inline fn lo(self: U256) u128 {
        return @truncate(self.v);
    }
    pub inline fn hi(self: U256) u128 {
        return @truncate(self.v >> 128);
    }

    pub inline fn from_hi_lo(high: u128, low: u128) U256 {
        return U256{ .v = (@as(u256, high) << 128) | @as(u256, low) };
    }
    pub inline fn from_lo(low: u128) U256 {
        return U256{ .v = @as(u256, low) };
    }
    pub inline fn zero() U256 {
        return U256{ .v = 0 };
    }
    pub inline fn one() U256 {
        return U256{ .v = 1 };
    }

    /// Primitive-interior sugar (Section 3.4); internal -- core uses bitLen_int_256.
    pub inline fn bitLen(self: U256) i64 {
        return 256 - @as(i64, @clz(self.v));
    }

    // Decimal parse/print (§3.4; debug + test support). The core compute path never
    // touches them. Parsing takes underscores and aborts on a non-digit or more than
    // 77 significant digits; printing writes into a caller buffer (D-Z7: no allocator).

    /// Parses an unsigned decimal string (underscores allowed, leading zeros
    /// stripped), accumulating 19-digit chunks. Up to 77 significant digits;
    /// anything else is impossible.
    pub fn from(str: []const u8) U256 {
        var result = U256.zero();
        var accumulator19: u64 = 0;
        var accumulator19_digit_count: i64 = 0;
        var total_significant_digits: i64 = 0;
        var seen_non_zero = false;

        var k: usize = 0;
        while (k < str.len) {
            const byte = str[k];
            k += 1;
            if (byte == 0x5F) { // '_'
                continue;
            }
            if ((byte < 0x30) or (byte > 0x39)) {
                impossible("U256.from: invalid character");
            }
            const digit: u64 = byte - 0x30;

            // Leading-zero stripping: skip '0' until a non-zero is seen.
            if (!seen_non_zero) {
                if (digit == 0) {
                    continue;
                }
                seen_non_zero = true;
            }

            total_significant_digits += 1;
            if (total_significant_digits > 77) {
                impossible("U256.from: more than 77 significant digits");
            }

            accumulator19 = accumulator19 *% 10 +% digit;
            accumulator19_digit_count += 1;

            if (accumulator19_digit_count == 19) {
                result = mulpow10.fusedMulPow10Add_256_256x64(result, 19, accumulator19);
                accumulator19 = 0;
                accumulator19_digit_count = 0;
            }
        }

        // Tail flush.
        if (accumulator19_digit_count > 0) {
            result = mulpow10.fusedMulPow10Add_256_256x64(result, accumulator19_digit_count, accumulator19);
        }
        return result;
    }

    /// Renders a U256 as a decimal string into `out` (must hold >= 78 bytes),
    /// returning the written slice.
    pub fn description(self: U256, out: []u8) []const u8 {
        var digit_count = calc.digitLen_int_256(self.dw0(), self.dw1(), self.dw2(), self.dw3());
        if (digit_count == 0) {
            out[0] = '0';
            return out[0..1];
        }
        // Extract 19-digit chunks from the low end (10^19 fits u64, so the 256/64
        // divide gives a hardware 128/64 per limb); collect them, emit high-first.
        const chunk_divisor: u64 = 10_000_000_000_000_000_000;
        var chunks: [8]u64 = undefined;
        var nchunks: usize = 0;
        var current = self;
        while (digit_count > 19) {
            const qr = divrem64.divRem256by64_typed(current, chunk_divisor);
            chunks[nchunks] = @bitCast(qr.remDw0);
            nchunks += 1;
            current = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
            digit_count -= 19;
        }
        var w: usize = 0;
        // Most-significant chunk: the remaining digits all live in the low half.
        const head = std.fmt.bufPrint(out[w..], "{d}", .{current.lo()}) catch unreachable;
        w += head.len;
        var i = nchunks;
        while (i > 0) {
            i -= 1;
            const c = std.fmt.bufPrint(out[w..], "{d:0>19}", .{chunks[i]}) catch unreachable;
            w += c.len;
        }
        return out[0..w];
    }
};

/// −1/0/+1 unsigned 256-bit compare (the cross-language uniform seam).
pub inline fn cmp_int_256x256(
    xDw0: i64,
    xDw1: i64,
    xDw2: i64,
    xDw3: i64,
    yDw0: i64,
    yDw1: i64,
    yDw2: i64,
    yDw3: i64,
) i64 {
    const x = U256.new(xDw0, xDw1, xDw2, xDw3).v;
    const y = U256.new(yDw0, yDw1, yDw2, yDw3).v;
    return if (x < y) -1 else if (x == y) 0 else 1;
}

// MARK: - The U256 shift family (native; §4.2)

/// Returns `x` shifted left by exactly 1 bit.
pub inline fn shl1_256_256(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64) U256 {
    return U256{ .v = U256.new(xDw0, xDw1, xDw2, xDw3).v << 1 };
}

/// Returns `x` shifted right by exactly 1 bit.
/// The bottom bit of `hi` flows into the top bit of the new `lo`.
pub inline fn shr1_256_256(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64) U256 {
    return U256{ .v = U256.new(xDw0, xDw1, xDw2, xDw3).v >> 1 };
}

/// Returns `x` shifted right by `n` bits; `n` in `0..<256`.
pub inline fn shr_256_256(xDw0: i64, xDw1: i64, xDw2: i64, xDw3: i64, n: i64) U256 {
    verify((n >= 0) and (n < 256), "");
    return U256{ .v = U256.new(xDw0, xDw1, xDw2, xDw3).v >> @as(u8, @intCast(n)) };
}

/// Primitive-interior typed spelling (§3.4); internal — invisible to core.
pub inline fn shr_256_256_typed(x: U256, n: i64) U256 {
    return shr_256_256(x.dw0(), x.dw1(), x.dw2(), x.dw3(), n);
}
