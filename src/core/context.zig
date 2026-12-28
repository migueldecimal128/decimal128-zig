// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Configuration and flag-accumulation context for decimal128 arithmetic. A Context
//! carries a rounding direction that governs how inexact results are rounded, and a
//! shared Flags sink that accumulates the IEEE 754 exception flags raised by operations
//! performed through it. Operations without a context round ties-to-even and track no
//! flags.
//!
//! Reference semantics: passing a context hands over a shared reference; a change to
//! its rounding or its flags sink is visible to every holder. withRounding returns a new
//! context that shares the same Flags sink, so a sequence of operations under different
//! rounding modes accumulates every raised flag into one sink; withRoundingAndNewFlags
//! starts a fresh sink.
//!
//! Concurrency: a context and its Flags are for use within a single task. To use
//! contexts from several tasks, construct one per task and aggregate the flags at the
//! end.
//!
//! In Zig: no heap (CrossPlatformArchitecture.md Section 4.7). A Context is a small
//! value, and the Flags sink is a caller-owned struct the Context refers to by pointer.
//! A non-null `*Context` is _ctx; a `?*Context` is _ctxnull.

const std = @import("std");
const d128mod = @import("d128.zig");
const D128 = d128mod.D128;
const Exception754 = @import("exception754.zig").Exception754;
const Flags = @import("flags.zig").Flags;
const InvalidCause = @import("invalid_cause.zig").InvalidCause;
const Round = @import("round.zig").Round;
const verify = @import("../verify.zig").verify;

pub const Context = struct {
    round: Round, // the rounding direction applied to inexact results
    flags: *Flags, // shared, non-owning flag sink

    /// Designated constructor over a rounding direction and caller-owned sink.
    pub inline fn make(rounding: Round, flags: *Flags) Context {
        return Context{ .round = rounding, .flags = flags };
    }

    /// IEEE 754 default context. Equivalent to `Context()`.
    pub inline fn ieee754(flags: *Flags) Context {
        return Context.make(Round.ROUND_TIES_TO_EVEN, flags);
    }

    /// Returns a new context with the given rounding direction.
    /// The returned context shares the same `flags` reference as `self`.
    pub inline fn withRounding(self: *const Context, newRounding: Round) Context {
        return Context.make(newRounding, self.flags);
    }

    /// Returns a new context with the given rounding direction and a
    /// fresh, empty `Flags` sink.
    pub inline fn withRoundingAndNewFlags(newRounding: Round, newSink: *Flags) Context {
        return Context.make(newRounding, newSink);
    }

    /// Whether the given exception flag is currently set.
    pub inline fn isSet(self: *const Context, exception: Exception754) bool {
        return self.flags.isSet(exception);
    }
    /// Convenience predicate for the `overflow` flag.
    pub inline fn isOverflow(self: *const Context) bool {
        return self.isSet(.OVERFLOW);
    }
    /// Convenience predicate for the `underflow` flag.
    pub inline fn isUnderflow(self: *const Context) bool {
        return self.isSet(.UNDERFLOW);
    }
    /// Canonical letter rendering of the signaled exceptions (see `Flags`).
    pub inline fn exceptionLetters(self: *const Context, out: []u8) usize {
        return self.flags.exceptionLetters(out);
    }
    /// The raised exception flags as the raw `Int` bit word, bit positions per
    /// `Exception754` (`INVALID_OPERATION=0 ... INEXACT=4`). This is the Int-typed
    /// boundary the wrapper reads to build its public `DecimalFlags` OptionSet
    /// (CrossPlatformArchitecture.md Section 6.4); only the low 5 bits are ever set.
    pub inline fn exceptionFlagsInt(self: *const Context) i64 {
        return self.flags.raw();
    }
};

/// Whether this context's rounding direction is `towardNegative`.
pub inline fn isRoundTowardNegative(ctx: *const Context) bool {
    return ctx.round.code == Round.ROUND_TOWARD_NEGATIVE.code;
}

/// The context-free counterpart of isRoundTowardNegative, used where no context
/// is threaded: always false (the default rounding is ties-to-even).
pub inline fn isRoundTowardNegative_quiet() bool {
    return false;
}

// MARK: - D128-valued signal helpers
//
// The `_ctxnull` inexact family require a live context (called only after a null
// check by finalize); the div-by-zero / invalid / NaN helpers accept `?*Context`.

/// Signals inexact and returns d.
pub inline fn ctxSignalInexact_ctxnull(ctx: *Context, d: D128) D128 {
    ctx.flags.set(.INEXACT);
    return d;
}

/// Signals overflow and inexact, and returns d.
pub inline fn ctxSignalInexactOverflow_ctxnull(ctx: *Context, d: D128) D128 {
    ctx.flags.set(.OVERFLOW);
    ctx.flags.set(.INEXACT);
    return d;
}

pub inline fn ctxSignalInexactUnderflow_ctxnull(ctx: *Context, d: D128) D128 {
    ctx.flags.set(.UNDERFLOW);
    ctx.flags.set(.INEXACT);
    return d;
}

/// Signals divisionByZero (when ctxnull is non-nil) and returns the infinity of
/// the given sign.
pub fn ctxSignalDivByZero_ctxnull(ctxnull: ?*Context, sign: bool) D128 {
    if (ctxnull) |c| {
        c.flags.set(.DIVISION_BY_ZERO);
    }
    return if (sign) d128mod.D128_NEG_INFINITY else d128mod.D128_POS_INFINITY;
}

/// Signals invalidOperation (when ctxnull is non-nil) and returns result.
pub fn ctxSignalInvalidOperation_ctxnull(ctxnull: ?*Context, cause: InvalidCause, result: D128) D128 {
    _ = cause;
    if (ctxnull) |c| {
        c.flags.set(.INVALID_OPERATION);
    }
    return result;
}

/// Returns nan quieted and signals invalidOperation (when ctxnull is non-nil).
/// The operand must be a NaN; callers pass one only when an operand was
/// signaling.
pub fn ctxSignalSNanOperandFound_ctxnull(ctxnull: ?*Context, nan: D128) D128 {
    verify(d128mod.d128_isNaN(nan), "");
    const quietedNaN = if (d128mod.d128_isSignaling(nan)) d128mod.d128_quieted(nan) else nan;
    if (ctxnull) |c| {
        c.flags.set(.INVALID_OPERATION);
    }
    return quietedNaN;
}

/// Selects and propagates the NaN of a two-operand operation: x's, unless only
/// y is a NaN or only y is signaling. If either operand is signaling, the
/// result is quieted and invalidOperation is signaled.
pub fn ctxNanOperand2_ctxnull(ctxnull: ?*Context, x: D128, y: D128) D128 {
    verify(d128mod.d128_isNaN(x) or d128mod.d128_isNaN(y), "");
    const takeY = !d128mod.d128_isNaN(x) or (d128mod.d128_isSignaling(y) and !d128mod.d128_isSignaling(x));
    const theNaN = if (takeY) y else x;
    verify(d128mod.d128_isNaN(theNaN), "");
    const isSignaling = d128mod.d128_isSignaling(x) or d128mod.d128_isSignaling(y);
    if (!isSignaling) {
        return theNaN;
    }
    return ctxSignalSNanOperandFound_ctxnull(ctxnull, theNaN);
}

/// Propagates a single NaN operand: a quiet NaN unchanged; a signaling NaN
/// quieted, with invalidOperation signaled.
pub fn ctxNanOperand1_ctxnull(ctxnull: ?*Context, x: D128) D128 {
    verify(d128mod.d128_isNaN(x), "");
    if (d128mod.d128_isQuietNaN(x)) {
        return x;
    }
    return ctxSignalSNanOperandFound_ctxnull(ctxnull, x);
}

/// Convenience: signal INVALID_OPERATION yielding a default quiet NaN.
// MARK: - Quiet-path counterparts (no context, no flags)

pub inline fn signalDivByZero_quiet(resultSign: bool) D128 {
    return if (resultSign) d128mod.D128_NEG_INFINITY else d128mod.D128_POS_INFINITY;
}

pub inline fn signalInexactOverflow_quiet(dec: D128) D128 {
    return dec;
}

pub inline fn signalInexactUnderflow_quiet(dec: D128) D128 {
    return dec;
}

pub inline fn signalInvalidCmp754_quiet() void {}

pub inline fn signalSNanOperandFound_quiet(theNaN: D128) D128 {
    verify(d128mod.d128_isNaN(theNaN), "");
    return d128mod.d128_quieted(theNaN);
}
