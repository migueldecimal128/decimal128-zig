//! Configuration + flag-accumulation context for decimal128 arithmetic. Carries
//! a rounding direction and a shared Flags sink accumulating the IEEE 754
//! exception flags raised by operations performed through it.
//!
//! No-heap model (§4.7): Swift's Context is a reference type whose builder
//! methods return a derived Context sharing the same Flags. The Zig port keeps
//! the sharing without a heap — a Context is a small value; the Flags sink is a
//! caller-owned struct the Context refers to by pointer. The `_ctx` / `_ctxnull`
//! seam: a non-null `*Context` is `_ctx`; a `?*Context` is `_ctxnull`.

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

    /// IEEE 754 default context: tiesToEven over the given sink.
    pub inline fn ieee754(flags: *Flags) Context {
        return Context.make(Round.ROUND_TIES_TO_EVEN, flags);
    }

    /// A derived context with a new rounding direction, sharing this sink.
    pub inline fn withRounding(self: *const Context, newRounding: Round) Context {
        return Context.make(newRounding, self.flags);
    }

    /// A derived context with a new rounding direction and a fresh caller sink.
    pub inline fn withRoundingAndNewFlags(newRounding: Round, newSink: *Flags) Context {
        return Context.make(newRounding, newSink);
    }

    pub inline fn isSet(self: *const Context, exception: Exception754) bool {
        return self.flags.isSet(exception);
    }
    pub inline fn isOverflow(self: *const Context) bool {
        return self.isSet(.OVERFLOW);
    }
    pub inline fn isUnderflow(self: *const Context) bool {
        return self.isSet(.UNDERFLOW);
    }
    pub inline fn exceptionLetters(self: *const Context, out: []u8) usize {
        return self.flags.exceptionLetters(out);
    }
};

pub inline fn isRoundTowardNegative(ctx: *const Context) bool {
    return ctx.round.code == Round.ROUND_TOWARD_NEGATIVE.code;
}

pub inline fn isRoundTowardNegative_quiet() bool {
    return false;
}

// MARK: - D128-valued signal helpers
//
// The `_ctxnull` inexact family require a live context (called only after a null
// check by finalize); the div-by-zero / invalid / NaN helpers accept `?*Context`.

pub inline fn ctxSignalInexact_ctxnull(ctx: *Context, d: D128) D128 {
    ctx.flags.set(.INEXACT);
    return d;
}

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

pub fn ctxSignalDivByZero_ctxnull(ctxnull: ?*Context, sign: bool) D128 {
    if (ctxnull) |c| {
        c.flags.set(.DIVISION_BY_ZERO);
    }
    return if (sign) d128mod.D128_NEG_INFINITY else d128mod.D128_POS_INFINITY;
}

pub fn ctxSignalInvalidOperation_ctxnull(ctxnull: ?*Context, cause: InvalidCause, result: D128) D128 {
    _ = cause;
    if (ctxnull) |c| {
        c.flags.set(.INVALID_OPERATION);
    }
    return result;
}

pub fn ctxSignalSNanOperandFound_ctxnull(ctxnull: ?*Context, nan: D128) D128 {
    verify(d128mod.d128_isNAN(nan), "");
    const quietedNaN = if (d128mod.d128_isSNAN(nan)) d128mod.d128_quieted(nan) else nan;
    if (ctxnull) |c| {
        c.flags.set(.INVALID_OPERATION);
    }
    return quietedNaN;
}

pub fn ctxNanOperand2_ctxnull(ctxnull: ?*Context, x: D128, y: D128) D128 {
    verify(d128mod.d128_isNAN(x) or d128mod.d128_isNAN(y), "");
    const takeY = !d128mod.d128_isNAN(x) or (d128mod.d128_isSNAN(y) and !d128mod.d128_isSNAN(x));
    const theNaN = if (takeY) y else x;
    verify(d128mod.d128_isNAN(theNaN), "");
    const isSignaling = d128mod.d128_isSNAN(x) or d128mod.d128_isSNAN(y);
    if (!isSignaling) {
        return theNaN;
    }
    return ctxSignalSNanOperandFound_ctxnull(ctxnull, theNaN);
}

pub fn ctxNanOperand1_ctxnull(ctxnull: ?*Context, x: D128) D128 {
    verify(d128mod.d128_isNAN(x), "");
    if (d128mod.d128_isQNAN(x)) {
        return x;
    }
    return ctxSignalSNanOperandFound_ctxnull(ctxnull, x);
}

/// Convenience: signal INVALID_OPERATION yielding a default quiet NaN.
pub inline fn ctxSignalInvalidOperationQNan(ctxnull: ?*Context, cause: InvalidCause) D128 {
    return ctxSignalInvalidOperation_ctxnull(ctxnull, cause, d128mod.D128_QNAN0);
}

// MARK: - Quiet-path counterparts (no context, no flags)

pub inline fn signalInvalidOperation_quiet(invalidCause: InvalidCause) D128 {
    _ = invalidCause;
    return d128mod.D128_QNAN0;
}

pub inline fn signalInvalidOperationWithNaN_quiet(invalidCause: InvalidCause, theNaN: D128) D128 {
    _ = invalidCause;
    return theNaN;
}

pub inline fn signalDivByZero_quiet(resultSign: bool) D128 {
    return if (resultSign) d128mod.D128_NEG_INFINITY else d128mod.D128_POS_INFINITY;
}

pub inline fn signalInexactOverflow_quiet(dec: D128) D128 {
    return dec;
}

pub inline fn signalInexactUnderflow_quiet(dec: D128) D128 {
    return dec;
}

pub inline fn signalInvalidCompare_quiet() void {}

pub inline fn signalSNanOperandFound_quiet(theNaN: D128) D128 {
    verify(d128mod.d128_isNAN(theNaN), "");
    return d128mod.d128_quieted(theNaN);
}

// MARK: - Tests

const expect = std.testing.expect;

test "context threads flags through a shared sink" {
    var sink = Flags.new();
    var ctx = Context.ieee754(&sink);
    _ = ctxSignalInexact_ctxnull(&ctx, d128mod.D128_ZERO);
    try expect(ctx.isSet(.INEXACT));
    try expect(!ctx.isOverflow());
    // A derived context shares the same sink.
    var d = ctx.withRounding(Round.ROUND_TOWARD_ZERO);
    _ = ctxSignalInexactOverflow_ctxnull(&d, d128mod.D128_ZERO);
    try expect(ctx.isOverflow()); // visible through the original
}

test "ctxnull helpers tolerate a null context" {
    const inf = ctxSignalDivByZero_ctxnull(null, true);
    try expect(d128mod.d128_isINF(inf) and d128mod.d128_isNegative(inf));
    const q = ctxSignalInvalidOperationQNan(null, .OTHER);
    try expect(d128mod.d128_isQNAN(q));
}

test "sNaN operand quiets and signals" {
    var sink = Flags.new();
    var ctx = Context.ieee754(&sink);
    const snan = d128mod.d128_nan_64x64(false, true, 3, 0);
    const r = ctxNanOperand1_ctxnull(&ctx, snan);
    try expect(d128mod.d128_isQNAN(r));
    try expect(ctx.isSet(.INVALID_OPERATION));
}
