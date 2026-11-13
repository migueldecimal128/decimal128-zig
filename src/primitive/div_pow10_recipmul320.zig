//! 320-bit-dividend recipmul divPow10 kernel for the D48 domain
//! (D48ZigWorkOrder.md Z-5, Z-6; Swift DivPow10RecipMul320.swift). The 256-bit
//! kernel (D47) one tier up: strip k-1 low bits (the 2^(k-1) factor of 10^k),
//! multiply by the 5^k reciprocal M = ceil(2^S / 5^k) (<= 320 bits), take
//! P >> S = 2q + roundBit, and classify the residue from the product bits.
//! Contract: 1 <= k <= 96, x < 10^96 (every D48 intermediate). Tables in
//! div_pow10_recipmul320_tables.zig (generated).

const std = @import("std");
const verify = @import("../verify.zig").verify;
const residue = @import("residue.zig");
const Residue = residue.Residue;
const u320m = @import("u320.zig");
const U320 = u320m.U320;
const mulm = @import("u320_mul.zig");
const pow10m = @import("u320_pow10.zig");
const Quot320Residue = @import("quot320_residue.zig").Quot320Residue;
const tables = @import("div_pow10_recipmul320_tables.zig");

/// BCE mask for the 128-entry RMP10_320 tables.
pub const RMP10_320_BCE: i64 = 0x7F;

inline fn mIdx(k: i64) usize {
    return @intCast(k & RMP10_320_BCE);
}

// M as five dwords (the cross-port surface); recombined into one load.
pub inline fn rmp10_320_m_dw0(k: i64) i64 {
    return @bitCast(@as(u64, @truncate(tables.RMP10_320_M[mIdx(k)])));
}
pub inline fn rmp10_320_m_dw1(k: i64) i64 {
    return @bitCast(@as(u64, @truncate(tables.RMP10_320_M[mIdx(k)] >> 64)));
}
pub inline fn rmp10_320_m_dw2(k: i64) i64 {
    return @bitCast(@as(u64, @truncate(tables.RMP10_320_M[mIdx(k)] >> 128)));
}
pub inline fn rmp10_320_m_dw3(k: i64) i64 {
    return @bitCast(@as(u64, @truncate(tables.RMP10_320_M[mIdx(k)] >> 192)));
}
pub inline fn rmp10_320_m_dw4(k: i64) i64 {
    return @bitCast(@as(u64, @truncate(tables.RMP10_320_M[mIdx(k)] >> 256)));
}
pub inline fn rmp10_320_s(k: i64) i64 {
    return tables.RMP10_320_S[mIdx(k)];
}

pub fn divPow10_q320res_320_recipmul(x: U320, k: i64) Quot320Residue {
    return recipmul320(x, k);
}

// Fixed-k entry points for d48_finalize_320's common drops: a 95-96-digit
// product loses 47 or 48 digits, a 49-digit quotient 1. `recipmul320` is an
// `inline fn`, so with a literal k the table reads, the shift amounts and the
// limb selection fold at compile time.
pub fn divPow10_q320res_320_recipmul_48(x: U320) Quot320Residue {
    return recipmul320(x, 48);
}

pub fn divPow10_q320res_320_recipmul_47(x: U320) Quot320Residue {
    return recipmul320(x, 47);
}

pub fn divPow10_q320res_320_recipmul_1(x: U320) Quot320Residue {
    return recipmul320(x, 1);
}

inline fn recipmul320(x: U320, k: i64) Quot320Residue {
    verify((k >= 1) and (k <= 96), "");
    verify(pow10m.cmp_int_320_pow10(x, 96) < 0, "x >= 10^96");
    const m = U320.new(rmp10_320_m_dw0(k), rmp10_320_m_dw1(k), rmp10_320_m_dw2(k), rmp10_320_m_dw3(k), rmp10_320_m_dw4(k));
    const s = rmp10_320_s(k);
    verify((s >= 322) and (s <= 447), ""); // gen_recipmul320: S - 320 in 2..127

    // Strip k-1 low bits (the 2^(k-1) factor of 10^k); track them as sticky.
    const a = u320m.shr_320_320(x, k - 1);
    const stickyAlfa = u320m.lowBitsNonZero_320(x, k - 1);

    // P = A * M (640-bit), P >> S = pHi >> (S - 320) = 2q + roundBit: q is pHi
    // shifted one bit further, and the round bit is bit S - 320 of pHi (S - 320
    // is 2..127, so it is in the low 128 bits).
    const p = mulm.mulWide_640_320x320(a, m);
    const sh = s - 320;
    const q = u320m.shr_320_320(p.hi, sh + 1);
    const low128: u128 = @truncate(p.hi.v);
    const roundBit = ((low128 >> @intCast(sh)) & 1) != 0;

    // stickyBeta = (P mod 2^S) >= M, without a 640-bit compare: high fraction
    // bits (pHi mod 2^(S-320)) nonzero -> >= 2^320 > M; else compare pLo with M.
    const stickyBeta = u320m.lowBitsNonZero_320(p.hi, sh) or !u320m.isLt_bool_320x320(p.lo, m);
    const sticky = stickyAlfa or stickyBeta;

    const res: Residue = if (roundBit and sticky)
        residue.RESIDUE_GT_HALF
    else if (roundBit)
        residue.RESIDUE_HALF
    else if (sticky)
        residue.RESIDUE_LT_HALF
    else
        residue.RESIDUE_EXACT;
    return Quot320Residue.new(q, res);
}

/// x / 10^k with the residue of the discarded digits, 0 <= k <= 96, x < 10^96.
pub fn divPow10_q320res(x: U320, k: i64) Quot320Residue {
    if (k == 0) {
        return Quot320Residue.new(x, residue.RESIDUE_EXACT);
    }
    return divPow10_q320res_320_recipmul(x, k);
}

/// As divPow10_q320res, but any k >= 0: beyond 96 the quotient is 0 and x
/// (< 10^96 <= 10^(k-1)) is under half a unit unless it is zero.
pub fn divPow10_checked_q320res(x: U320, k: i64) Quot320Residue {
    verify(k >= 0, "");
    if (k <= 96) {
        return divPow10_q320res(x, k);
    }
    return Quot320Residue.new(U320.zero(), if (x.isZero()) residue.RESIDUE_EXACT else residue.RESIDUE_LT_HALF);
}
