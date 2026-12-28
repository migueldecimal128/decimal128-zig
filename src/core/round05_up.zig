// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The cold route for GDAS round-05up. The rounding engine (round.zig, finalize.zig)
//! never sees ROUND_05_UP. Instead, each operation's rounding entry recognizes it and
//! re-enters itself with ROUND_TOWARD_ZERO and a local flag sink, then finishes here:
//! when the truncated result is inexact and its last digit is 0 or 5, add one unit in
//! the last place.
//!
//! That gives the round-05up result because the two directions agree on everything
//! but that one digit:
//! - Round-05up truncates, then moves away from zero only when the discarded digits
//!   are nonzero and the kept last digit is 0 or 5.
//! - Adding one to a last digit of 0 or 5 never carries, so the exponent and the
//!   digit count are those of the truncated result.
//! - On overflow, toward-zero gives the largest finite value, whose last digit is 9,
//!   so it is unchanged; round-05up also gives the largest finite value.
//! - A result that toward-zero collapses to zero is inexact with last digit 0, so it
//!   becomes one unit at the result's exponent (for underflow, the smallest
//!   subnormal), the round-05up result.
//! - The flags are the same: the increment never crosses into or out of the
//!   subnormal range, and never reaches the overflow threshold.
//!
//! In Zig: no closures in the core (CrossPlatformArchitecture.md Section 4), so each
//! entry spells the re-entry itself:
//!
//!     if (rounding.code == Round.ROUND_05_UP.code) {
//!         var local = Flags.new();
//!         var tz = Context.make(Round.ROUND_TOWARD_ZERO, &local);
//!         return round05Up_finish_ctxnull(op_rnd_ctxnull(..., Round.ROUND_TOWARD_ZERO, &tz),
//!                                         &local, ctxnull);
//!     }

const d = @import("d128.zig");
const D128 = d.D128;
const Context = @import("context.zig").Context;
const Flags = @import("flags.zig").Flags;
const verify = @import("../verify.zig").verify;

/// Round-05up from the toward-zero result: adds one unit in the last place when
/// inexact is set and the finite result's last digit is 0 or 5; otherwise returns
/// truncated unchanged.
pub fn round05Up_fromTowardZero(truncated: D128, inexact: bool) D128 {
    if (!inexact or !d.d128_isFinite(truncated)) {
        return truncated;
    }
    // A last digit of 0 or 5 is a coefficient that is a multiple of 5.
    const coeff = d.d128_u128(truncated);
    if (!isMultipleOf5_128(coeff.dw0(), coeff.dw1())) {
        return truncated;
    }
    // The coefficient ends in 0 or 5, so it is at most 10^34 - 5: one more stays
    // canonical, and the carry out of the low word lands in the coefficient bits
    // of the high word, leaving the sign and exponent alone.
    const lo = truncated.ubdLo64 +% 1;
    const hi = truncated.ubdHi64 +% @as(i64, @intFromBool(lo == 0));
    const r = D128.new(lo, hi);
    verify(d.d128_qExp(r) == d.d128_qExp(truncated), "");
    return r;
}

/// Adds every flag in local to ctxnull's sink (no-op for a null context).
pub fn round05Up_mergeFlags_ctxnull(local: *const Flags, ctxnull: ?*Context) void {
    if (ctxnull) |ctx| {
        ctx.flags.bits |= local.bits;
    }
}

/// Finishes the route: merges the local flags into ctxnull and applies
/// round05Up_fromTowardZero with the local inexact flag.
pub fn round05Up_finish_ctxnull(truncated: D128, local: *const Flags, ctxnull: ?*Context) D128 {
    round05Up_mergeFlags_ctxnull(local, ctxnull);
    return round05Up_fromTowardZero(truncated, local.isSet(.INEXACT));
}

/// Whether the 128-bit unsigned value (dw1:dw0) is a multiple of 5. Because
/// 2^32 = 1 (mod 5), the value is congruent to the sum of its four 32-bit
/// pieces; that sum is below 2^34, so one signed remainder finishes it.
fn isMultipleOf5_128(dw0: i64, dw1: i64) bool {
    const mask: i64 = 0xFFFF_FFFF;
    const sum = (dw0 & mask) + ((dw0 >> 32) & mask) + (dw1 & mask) + ((dw1 >> 32) & mask);
    return @rem(sum, 5) == 0;
}
