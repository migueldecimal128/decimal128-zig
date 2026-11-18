//! Single Barrett-reduction step for a 64-bit dividend chunk (D10). Given
//! dividend `dw`, denominator `denom`, and precomputed `mu = floor(2^64 /
//! denom)`, returns (q, r) with `dw = q·denom + r`, `0 <= r < denom`. qHat =
//! (dw·mu)>>64 is never above the true quotient and at most 1 below it, so one
//! conditional subtract corrects exactly. Requires `dw < 2^64` and a
//! contract-satisfying (mu, denom) pair (e.g. a tabulated 5^k denominator).

const std = @import("std");
const Quot64Rem64 = @import("quot64_rem64.zig").Quot64Rem64;
const umulHi_64_64x64 = @import("tier0.zig").umulHi_64_64x64;

/// Single Barrett-reduction step for a 64-bit dividend chunk (D10).
///
/// Given dividend `dw`, denominator `denom`, and precomputed reciprocal
/// `mu = floor(2^64 / denom)`, returns `(q, r)` with `dw = q * denom + r`
/// and `0 <= r < denom`.
///
/// `qHat = (dw * mu) >> 64` is never above the true quotient and at most 1
/// below it, so a single conditional subtract corrects `q` and `r` exactly.
/// Requires `dw < 2^64` and a `mu`/`denom` pair satisfying the contract
/// above (e.g. a tabulated `5^k` denominator); a wider dividend could need
/// more than one correction.
pub inline fn divRem_q64r64_64x64x64_mu_barrettStep(dw: i64, denom: i64, mu: i64) Quot64Rem64 {
    const udw: u64 = @bitCast(dw);
    const udenom: u64 = @bitCast(denom);
    const qHat: u64 = @bitCast(umulHi_64_64x64(dw, mu));
    const rHat: u64 = udw -% qHat *% udenom;
    const rMinusDenom: u64 = rHat -% udenom;
    const underflow = rHat < udenom;
    const q: u64 = qHat +% @as(u64, if (underflow) 0 else 1);
    const r: u64 = if (underflow) rHat else rMinusDenom;
    return Quot64Rem64.new(@bitCast(q), @bitCast(r));
}
