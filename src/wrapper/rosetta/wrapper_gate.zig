// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Rosetta — public-wrapper variant (WrapperLayer.md §7 / RustCorePort wrapper.rs).
//! Drives the dectest, fptest, and Intel corpora through the PUBLIC `Decimal128`
//! API (no engine access), reusing the neutral case parsers; only the dispatch +
//! comparison differ from the core gate. The real proof that the wrapper
//! transduces the validated engine.
//!
//!   - operands  -> public construction: fromBid128/fromDpd128 for hex,
//!                  ctx.parseOrNaN for dectest decimals (round + flag on parse),
//!                  Decimal128.parseOrNaN elsewhere, + Q/S NaN literals.
//!   - operation -> public Decimal128 / DecimalContext / Rounding methods,
//!                  flag-tracked via the DecimalContext sink.
//!   - result    -> compared by rendered string / canonical BID pattern / Int /
//!                  DecimalComparison; flags via DecimalFlags.
//!
//! Intel expected values go through the core runner's Intel expectation-normalize
//! (NaN payload, min/max Number cohort) by reference before the compare
//! (WrapperIntelNormalizeWorkOrder.md WN-1/WN-2), so every Intel line is checked
//! exactly. fptest trap-enabled lines are un-wrapped by the core runner's trap
//! un-wrap by reference (WrapperSkipParityWorkOrder.md WS-1/WS-2), and every
//! other line the core runner checks is checked here too, so the only skips are
//! the shared dectest/Intel skip lists (counted by reason, never failed).

const std = @import("std");

const w = @import("../decimal128.zig");
const Decimal128 = w.Decimal128;
const DecimalContext = w.DecimalContext;
const Rounding = w.Rounding;
const DecimalComparison = w.DecimalComparison;
const DecimalStyle = w.DecimalStyle;
const DecimalFlags = w.DecimalFlags;

const cse = @import("../../core/rosetta/case.zig");
const Case = cse.Case;
const Source = cse.Source;
const parsers = @import("../../core/rosetta/parsers.zig");
const native_corpus = @import("../../core/rosetta/native_corpus.zig");
const coreGate = @import("../../core/rosetta/dispatch.zig");
const shared = @import("../../core/rosetta/shared.zig");
const report = @import("../../core/rosetta/report.zig");
const Round = @import("../../core/round.zig").Round;

// MARK: - Outcome

pub const Outcome = struct {
    passed: u64 = 0,
    failed: u64 = 0,
    skipped: u64 = 0,
    failures: std.ArrayList([]const u8) = .empty,
    /// Skip count per reason, printed after the totals (as Swift's runner does).
    reasons: std.StringArrayHashMapUnmanaged(u64) = .empty,
    last_reason: []const u8 = "",

    fn skip(self: *Outcome, a: std.mem.Allocator, reason: []const u8) void {
        self.skipped += 1;
        const gop = self.reasons.getOrPut(a, reason) catch @panic("oom");
        if (!gop.found_existing) gop.value_ptr.* = 0;
        gop.value_ptr.* += 1;
        self.last_reason = reason;
    }

    /// Undo the last skip (a native line the wrapper skips is a failure instead).
    fn unskip(self: *Outcome) void {
        self.skipped -= 1;
        if (self.reasons.getPtr(self.last_reason)) |n| n.* -= 1;
    }
};

/// Why a plan was skipped: a fixed label, plus a detail (the op name) for
/// "no dispatch arm".
const SkipWhy = struct { label: []const u8, detail: []const u8 = "" };

const FAILURE_CAP: usize = 40;

// MARK: - Plan

const DecPlan = struct { value: Decimal128, style: DecimalStyle, check_flags: bool };
// A rounding-bearing op evaluated through BOTH the `_ctx` (flag-tracking) and the
// `_rnd` (flag-free, direction-on-`Rounding`) wrapper surfaces. The two must be
// bit-identical (they forward to the same core body); the `_ctx` result then
// carries the usual value/flags check against expected.
const DecRndPlan = struct { ctx_value: Decimal128, rnd_value: Decimal128, check_flags: bool };
const BoolPlan = struct { value: bool, check_flags: bool };
const CmpPlan = struct { value: DecimalComparison, check_flags: bool };
// `value` carries the i64 result, or — when `unsigned` is set — the u64 result
// reinterpreted as an i64 bit pattern (so values up to 2^64-1, e.g. Intel's 2^63
// invalid sentinel, round-trip). `compareInt` picks the parse/compare width.
const IntPlan = struct { value: i64, check_flags: bool, unsigned: bool = false };

const Plan = union(enum) {
    Dec: DecPlan,
    DecRnd: DecRndPlan,
    Bool: BoolPlan,
    Cmp: CmpPlan,
    Int: IntPlan,
    Skip: SkipWhy,
    // An unconditional pass the arm already adjudicated (e.g. strict parse
    // correctly rejected a malformed string — there is no value/flag column to
    // compare). And a hard failure with a ready-made diagnostic message.
    Pass,
    Fail: []const u8,
};

// MARK: - Operand / expected decode (public construction only)

fn opAt(case: *const Case, i: usize) []const u8 {
    if (i < case.operands.len) return case.operands[i];
    return "";
}

fn stripQuotes(s: []const u8) []const u8 {
    if ((s.len >= 2) and (s[0] == '\'') and (s[s.len - 1] == '\'')) return s[1 .. s.len - 1];
    return s;
}

/// Decode an operand/expected token via the *public* API. `pctx` non-null routes
/// plain decimals through the GDAS parse (round + flag on parse) — only dectest
/// operands do that; everything else decodes context-free.
fn decode(s: []const u8, pctx: ?*DecimalContext) ?Decimal128 {
    if (std.mem.eql(u8, s, "Q")) return Decimal128.nan;
    if (std.mem.eql(u8, s, "S")) return Decimal128.signalingNaN;
    if ((s.len > 0) and (s[0] == '#')) {
        const u = cse.dpd128ParseDecTestHex(s) orelse return null;
        return Decimal128.fromDpd128(u.v);
    }
    if ((s.len > 0) and (s[0] == '[')) {
        const u = cse.bid128ParseIntelHex(s) orelse return null;
        return Decimal128.fromBid128(u.v);
    }
    const t = stripQuotes(s);
    if (pctx) |c| return c.parseOrNaN(t);
    return Decimal128.parseOrNaN(t);
}

fn parseI64(s: []const u8) ?i64 {
    return std.fmt.parseInt(i64, stripQuotes(s), 10) catch null;
}

// MARK: - Dispatch

/// The fixed rounding direction encoded in a direction-fixed convertToInteger op
/// name (§11.2.3), or null.
fn toInt64Direction(op: []const u8) ?Rounding {
    if (eq(op, "to_int64_rnint") or eq(op, "to_int64_xrnint")) return .tiesToEven;
    if (eq(op, "to_int64_rninta") or eq(op, "to_int64_xrninta")) return .tiesToAway;
    if (eq(op, "to_int64_ceil") or eq(op, "to_int64_xceil")) return .towardPositive;
    if (eq(op, "to_int64_floor") or eq(op, "to_int64_xfloor")) return .towardNegative;
    if (eq(op, "to_int64_int") or eq(op, "to_int64_xint")) return .towardZero;
    return null;
}

/// The fixed rounding direction encoded in a direction-fixed unsigned
/// convertToInteger op name (§11.2.3), or null.
fn toUInt64Direction(op: []const u8) ?Rounding {
    if (eq(op, "to_uint64_rnint") or eq(op, "to_uint64_xrnint")) return .tiesToEven;
    if (eq(op, "to_uint64_rninta") or eq(op, "to_uint64_xrninta")) return .tiesToAway;
    if (eq(op, "to_uint64_ceil") or eq(op, "to_uint64_xceil")) return .towardPositive;
    if (eq(op, "to_uint64_floor") or eq(op, "to_uint64_xfloor")) return .towardNegative;
    if (eq(op, "to_uint64_int") or eq(op, "to_uint64_xint")) return .towardZero;
    return null;
}

inline fn eq(a: []const u8, comptime b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn dec(value: Decimal128, style: DecimalStyle, check_flags: bool) Plan {
    return .{ .Dec = .{ .value = value, .style = style, .check_flags = check_flags } };
}

fn decRnd(ctx_value: Decimal128, rnd_value: Decimal128, check_flags: bool) Plan {
    return .{ .DecRnd = .{ .ctx_value = ctx_value, .rnd_value = rnd_value, .check_flags = check_flags } };
}

fn plan(case: *const Case, ctx: *DecimalContext) Plan {
    const pc: ?*DecimalContext = if (case.source == .Dectest) ctx else null;
    const op = case.operation;

    // Quiet / signaling boolean compare predicates → derive from the three-way.
    if (isQuietPredicate(op)) return predCmp(case, ctx, pc, false);
    if (isSignalingPredicate(op)) return predCmp(case, ctx, pc, true);

    // Binary arithmetic (flag-tracked).
    if (eq(op, "add")) return bin2ctx(case, pc, ctx, DecimalContext.add);
    if (eq(op, "subtract")) return bin2ctx(case, pc, ctx, DecimalContext.subtract);
    if (eq(op, "multiply")) return bin2ctx(case, pc, ctx, DecimalContext.multiply);
    if (eq(op, "divide")) return bin2ctx(case, pc, ctx, DecimalContext.divide);

    // Ternary fma — cross-checked through the `_rnd` surface as well as `_ctx`.
    if (eq(op, "fma")) {
        const a = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const b = decode(opAt(case, 1), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const c = decode(opAt(case, 2), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const rnd = ctx.rounding;
        return decRnd(ctx.fma(a, b, c), rnd.fma(a, b, c), true);
    }
    // Cairo `*-` (a*b - c), test-only: composed from the public fma with -c,
    // except that a NaN c propagates unchanged (CairoVectorsWorkOrder.md C-4,
    // D-1 (a)). Cross-checked through `_rnd` as the fma arm is.
    if (eq(op, "fms")) {
        const a = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const b = decode(opAt(case, 1), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const c = decode(opAt(case, 2), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const nc = if (c.isNaN()) c else c.negated();
        const rnd = ctx.rounding;
        return decRnd(ctx.fma(a, b, nc), rnd.fma(a, b, nc), true);
    }

    // Unary math (flag-tracked `_ctx`, cross-checked against `_rnd`).
    if (eq(op, "sqrt")) return un1ctxRnd(case, pc, ctx, DecimalContext.squareRoot, Rounding.squareRoot);
    if (eq(op, "exp")) return un1ctxRnd(case, pc, ctx, DecimalContext.exp, Rounding.exp);
    if (eq(op, "exp10")) return un1ctxRnd(case, pc, ctx, DecimalContext.exp10, Rounding.exp10);
    if (eq(op, "log")) return un1ctxRnd(case, pc, ctx, DecimalContext.log, Rounding.log);
    if (eq(op, "log10")) return un1ctxRnd(case, pc, ctx, DecimalContext.log10, Rounding.log10);
    if (eq(op, "logp1")) return un1ctxRnd(case, pc, ctx, DecimalContext.logp1, Rounding.logp1);
    if (eq(op, "log2p1")) return un1ctxRnd(case, pc, ctx, DecimalContext.log2p1, Rounding.log2p1);
    if (eq(op, "log10p1")) return un1ctxRnd(case, pc, ctx, DecimalContext.log10p1, Rounding.log10p1);
    if (eq(op, "expm1")) return un1ctxRnd(case, pc, ctx, DecimalContext.expm1, Rounding.expm1);
    if (eq(op, "exp10m1")) return un1ctxRnd(case, pc, ctx, DecimalContext.exp10m1, Rounding.exp10m1);
    if (eq(op, "exp2")) return un1ctxRnd(case, pc, ctx, DecimalContext.exp2, Rounding.exp2);
    if (eq(op, "exp2m1")) return un1ctxRnd(case, pc, ctx, DecimalContext.exp2m1, Rounding.exp2m1);
    if (eq(op, "log2")) return un1ctxRnd(case, pc, ctx, DecimalContext.log2, Rounding.log2);
    if (eq(op, "rSqrt")) return un1ctxRnd(case, pc, ctx, DecimalContext.rSqrt, Rounding.rSqrt);
    if (eq(op, "square")) return un1ctxRnd(case, pc, ctx, DecimalContext.square, Rounding.square);

    // Native-only power/root/compound corpus — cross-checked `_ctx` vs `_rnd`.
    if (eq(op, "pow")) return bin2ctxRnd(case, pc, ctx, DecimalContext.pow, Rounding.pow);
    if (eq(op, "powr")) return bin2ctxRnd(case, pc, ctx, DecimalContext.powr, Rounding.powr);
    if (eq(op, "hypot")) return bin2ctxRnd(case, pc, ctx, DecimalContext.hypot, Rounding.hypot);
    if (eq(op, "pown")) return intCtxRnd(case, pc, ctx, DecimalContext.pown, Rounding.pown);
    if (eq(op, "rootn")) return intCtxRnd(case, pc, ctx, DecimalContext.rootn, Rounding.rootn);
    if (eq(op, "compound")) return intCtxRnd(case, pc, ctx, DecimalContext.compound, Rounding.compound);

    // Round to integral: context (flag-tracked) then quiet directed forms.
    if (eq(op, "tointegralx")) return un1ctx(case, pc, ctx, DecimalContext.roundToIntegral, true);
    if (eq(op, "round_integral_nearest_even")) return roundDir(case, pc, .tiesToEven);
    if (eq(op, "round_integral_nearest_away")) return roundDir(case, pc, .tiesToAway);
    if (eq(op, "round_integral_zero")) return roundDir(case, pc, .towardZero);
    if (eq(op, "round_integral_positive")) return roundDir(case, pc, .towardPositive);
    if (eq(op, "round_integral_negative")) return roundDir(case, pc, .towardNegative);

    // Remainder / integer division.
    if (eq(op, "remaindernear")) return bin2ctx(case, pc, ctx, DecimalContext.remainderNear);
    if (eq(op, "remainder")) return bin2ctx(case, pc, ctx, DecimalContext.remainderTrunc);
    if (eq(op, "divideint")) return bin2ctx(case, pc, ctx, DecimalContext.integerDivided);

    // min/max *Number forms (NaN-ignoring).
    if (eq(op, "max")) return bin2ctx(case, pc, ctx, DecimalContext.maximumNumber);
    if (eq(op, "min")) return bin2ctx(case, pc, ctx, DecimalContext.minimumNumber);
    if (eq(op, "maxmag")) return bin2ctx(case, pc, ctx, DecimalContext.maximumMagnitudeNumber);
    if (eq(op, "minmag")) return bin2ctx(case, pc, ctx, DecimalContext.minimumMagnitudeNumber);

    // min/max NaN-propagating forms — flag-tracked (a signaling NaN raises
    // invalidOperation); differ from the *Number forms only in quiet-NaN handling.
    if (eq(op, "maximum")) return bin2ctx(case, pc, ctx, DecimalContext.maximum);
    if (eq(op, "minimum")) return bin2ctx(case, pc, ctx, DecimalContext.minimum);
    if (eq(op, "maximummag")) return bin2ctx(case, pc, ctx, DecimalContext.maximumMagnitude);
    if (eq(op, "minimummag")) return bin2ctx(case, pc, ctx, DecimalContext.minimumMagnitude);

    // strip (quiet) / logB (flag-tracked).
    if (eq(op, "reduce")) return un1bare(case, pc, Decimal128.strippingTrailingZeros);
    if (eq(op, "logb")) return un1ctx(case, pc, ctx, DecimalContext.logB, true);

    // Bit-level magnitude / negate / copy / next (no flags).
    if (eq(op, "abs") or eq(op, "copyabs")) return un1bare(case, pc, Decimal128.magnitude);
    if (eq(op, "minus") or eq(op, "copynegate")) return un1bare(case, pc, Decimal128.negated);
    if (eq(op, "copy") or eq(op, "apply")) return un1bare(case, pc, ident);
    if (eq(op, "nextplus")) return un1bare(case, pc, Decimal128.nextUp);
    if (eq(op, "nextminus")) return un1bare(case, pc, Decimal128.nextDown);
    if (eq(op, "copysign")) {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const y = decode(opAt(case, 1), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        // copysign(x, y): magnitude of x, sign of y.
        return dec(Decimal128.fromSignMagnitude(y, x), .automatic, false);
    }

    // Quantum.
    if (eq(op, "quantize")) return bin2ctx(case, pc, ctx, DecimalContext.quantized);
    if (eq(op, "samequantum")) {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const y = decode(opAt(case, 1), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return .{ .Bool = .{ .value = x.hasSameQuantum(y), .check_flags = false } };
    }
    if (eq(op, "scaleb")) {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const n = parseI64(opAt(case, 1)) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return dec(ctx.scaled(x, n), .automatic, true);
    }

    // → Int: classification, quantum exponent, int64 conversions.
    if (eq(op, "ieeeclass")) {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        if (case.source == .Dectest) {
            // dectest spells the class as a name ("+Normal", "sNaN", ...).
            const got = coreGate.dectestClassName(x.decimalClass().code());
            if (std.mem.eql(u8, got, case.result)) return .Pass;
            return .{ .Fail = std.fmt.bufPrint(&failScratch, "class: got {s} want {s}", .{ got, case.result }) catch "class mismatch" };
        }
        return .{ .Int = .{ .value = @intFromEnum(x.decimalClass()), .check_flags = false } };
    }
    if (eq(op, "quantexp")) {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return .{ .Int = .{ .value = ctx.quantumExponent(x), .check_flags = true } };
    }
    // Convert to Int64 — 5 directions × {quiet, signal-inexact}. `evaluate` has
    // pre-set the context rounding to this op's fixed direction (§11.2.3).
    if (eq(op, "to_int64_rnint") or eq(op, "to_int64_rninta") or eq(op, "to_int64_ceil") or
        eq(op, "to_int64_floor") or eq(op, "to_int64_int"))
    {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return .{ .Int = .{ .value = ctx.toInt64(x), .check_flags = true } };
    }
    if (eq(op, "to_int64_xrnint") or eq(op, "to_int64_xrninta") or eq(op, "to_int64_xceil") or
        eq(op, "to_int64_xfloor") or eq(op, "to_int64_xint"))
    {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return .{ .Int = .{ .value = ctx.toInt64SignalingInexact(x), .check_flags = true } };
    }
    // Convert to UInt64 — 5 directions × {quiet, signal-inexact}. `evaluate` has
    // pre-set the context rounding to this op's fixed direction (§11.2.3). The u64
    // result is carried as an i64 bit pattern (unsigned = true).
    if (eq(op, "to_uint64_rnint") or eq(op, "to_uint64_rninta") or eq(op, "to_uint64_ceil") or
        eq(op, "to_uint64_floor") or eq(op, "to_uint64_int"))
    {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return .{ .Int = .{ .value = @bitCast(ctx.toUInt64(x)), .check_flags = true, .unsigned = true } };
    }
    if (eq(op, "to_uint64_xrnint") or eq(op, "to_uint64_xrninta") or eq(op, "to_uint64_xceil") or
        eq(op, "to_uint64_xfloor") or eq(op, "to_uint64_xint"))
    {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return .{ .Int = .{ .value = @bitCast(ctx.toUInt64SignalingInexact(x)), .check_flags = true, .unsigned = true } };
    }

    // Unary class predicates (no flags).
    if (eq(op, "isfinite")) return predBare(case, pc, Decimal128.isFinite);
    if (eq(op, "isinf")) return predBare(case, pc, Decimal128.isInfinite);
    if (eq(op, "isnan")) return predBare(case, pc, Decimal128.isNaN);
    if (eq(op, "isqnan")) return predBare(case, pc, isQnan);
    if (eq(op, "issignaling")) return predBare(case, pc, Decimal128.isSignalingNaN);
    if (eq(op, "isnormal")) return predBare(case, pc, Decimal128.isNormal);
    if (eq(op, "issubnormal")) return predBare(case, pc, Decimal128.isSubnormal);
    if (eq(op, "iszero")) return predBare(case, pc, Decimal128.isZero);
    if (eq(op, "issigned")) return predBare(case, pc, Decimal128.isSignNegative);

    // Range predicates (quiet Bool, no flags). Native corpus only.
    if (eq(op, "fitsint64")) return predBare(case, pc, Decimal128.fitsInt64);
    if (eq(op, "fitsuint64")) return predBare(case, pc, Decimal128.fitsUInt64);

    // Total order (no flags).
    if (eq(op, "totalorder")) {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const y = decode(opAt(case, 1), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return .{ .Bool = .{ .value = x.isTotallyOrdered(y), .check_flags = false } };
    }
    if (eq(op, "totalordermag")) {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const y = decode(opAt(case, 1), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return .{ .Bool = .{ .value = x.isTotallyOrderedByMagnitude(y), .check_flags = false } };
    }

    // Three-way comparisons.
    if (eq(op, "compare")) {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const y = decode(opAt(case, 1), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return .{ .Cmp = .{ .value = ctx.comparePartial(x, y), .check_flags = true } };
    }
    if (eq(op, "comparesig")) {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const y = decode(opAt(case, 1), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return .{ .Cmp = .{ .value = ctx.comparePartialSignaling(x, y), .check_flags = true } };
    }
    if (eq(op, "comparetotal")) {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const y = decode(opAt(case, 1), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return .{ .Cmp = .{ .value = x.totalOrdering(y), .check_flags = false } };
    }
    if (eq(op, "comparetotmag")) {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        const y = decode(opAt(case, 1), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return .{ .Cmp = .{ .value = x.totalMagnitudeOrdering(y), .check_flags = false } };
    }

    // decimal64 -> decimal128 widening decode via the public API. Operand 0 is a
    // 16-hex bid64/dpd64 word, parsed op-specifically (not the generic operand
    // decoder); exact, so no flags.
    if (eq(op, "from_bid64")) {
        const word = cse.decimal64Hex(opAt(case, 0)) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return dec(Decimal128.fromBid64(word), .automatic, false);
    }
    if (eq(op, "from_dpd64")) {
        const word = cse.decimal64Hex(opAt(case, 0)) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return dec(Decimal128.fromDpd64(word), .automatic, false);
    }

    // Strict parse (decimal character sequence -> Decimal128) via the public
    // failable `Decimal128.parse`. Native-only; operand 0 is the RAW string (NOT
    // the generic decode). A `FAIL` result asserts the parse returns null (→ an
    // unconditional pass); otherwise the parsed value is compared as a decimal.
    if (eq(op, "parse")) {
        const parsed = Decimal128.parse(opAt(case, 0));
        if (eq(case.result, "FAIL")) {
            if (parsed == null) return .Pass;
            return .{ .Fail = "d128_parse: input should have failed to parse" };
        }
        const v = parsed orelse return .{ .Fail = "d128_parse: input unexpectedly failed to parse" };
        return dec(v, .automatic, false);
    }

    // Formatting (parse already rounded + flagged an over-precision literal).
    if (eq(op, "tosci")) return un1bareStyle(case, pc, .automatic, true);
    if (eq(op, "toeng")) return un1bareStyle(case, pc, .engineering, true);
    if (eq(op, "toexp")) return un1bareStyle(case, pc, .exponential, true);
    if (eq(op, "toraw")) return un1bareStyle(case, pc, .coefficientExponent, true);
    if (eq(op, "tointellibbid")) return un1bareStyle(case, pc, .intelLibbid, true);

    // Intel-only conversions (RosettaCoveragePartitionWorkOrder.md Phase 1).
    if (eq(op, "from_int64")) {
        const n = parseI64(opAt(case, 0)) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return dec(Decimal128.fromInt(n), .automatic, false);
    }
    if (eq(op, "from_uint64")) {
        const n = std.fmt.parseInt(u64, opAt(case, 0), 10) catch return .{ .Skip = .{ .label = "operand-form" } };
        return dec(Decimal128.fromUInt(n), .automatic, false);
    }
    // Rounding parse: the context's direction, flags into the context.
    if (eq(op, "parse_ctx")) return dec(ctx.parseOrNaN(opAt(case, 0)), .automatic, true);
    // Quiet round-to-integral in the case's direction. The public quiet form
    // lives on Rounding and is flag-free, so only the value is checked.
    if (eq(op, "round_integral_mode")) {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return dec(ctx.rounding.roundToIntegral(x), .automatic, false);
    }
    // Convert to Int64, signaling inexact, in the case's direction (the context
    // already carries it).
    if (eq(op, "to_int64_xmode")) {
        const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
        return .{ .Int = .{ .value = ctx.toInt64SignalingInexact(x), .check_flags = true } };
    }

    return .{ .Skip = .{ .label = "op", .detail = op } };
}

// Backing store for a formatted .Fail message (copied when the failure is
// recorded; never needs to outlive the case).
var failScratch: [160]u8 = undefined;

fn ident(x: Decimal128) Decimal128 {
    return x;
}
fn isQnan(x: Decimal128) bool {
    return x.isNaN() and !x.isSignalingNaN();
}

// MARK: - Dispatch helpers

fn bin2ctx(case: *const Case, pc: ?*DecimalContext, ctx: *DecimalContext, comptime f: anytype) Plan {
    const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
    const y = decode(opAt(case, 1), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
    return dec(f(ctx, x, y), .automatic, true);
}

fn un1ctx(case: *const Case, pc: ?*DecimalContext, ctx: *DecimalContext, comptime f: anytype, check_flags: bool) Plan {
    const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
    return dec(f(ctx, x), .automatic, check_flags);
}

// The *Rnd helpers run a math op through both the `_ctx` (flag-tracking) and the
// `_rnd` (flag-free, direction on `Rounding`) surfaces; the two must be
// bit-identical. The `_ctx` result carries the value/flags check.
fn un1ctxRnd(case: *const Case, pc: ?*DecimalContext, ctx: *DecimalContext, comptime fCtx: anytype, comptime fRnd: anytype) Plan {
    const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
    const rnd = ctx.rounding;
    return decRnd(fCtx(ctx, x), fRnd(rnd, x), true);
}

fn bin2ctxRnd(case: *const Case, pc: ?*DecimalContext, ctx: *DecimalContext, comptime fCtx: anytype, comptime fRnd: anytype) Plan {
    const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
    const y = decode(opAt(case, 1), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
    const rnd = ctx.rounding;
    return decRnd(fCtx(ctx, x, y), fRnd(rnd, x, y), true);
}

fn intCtxRnd(case: *const Case, pc: ?*DecimalContext, ctx: *DecimalContext, comptime fCtx: anytype, comptime fRnd: anytype) Plan {
    const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
    const n = parseI64(opAt(case, 1)) orelse return .{ .Skip = .{ .label = "operand-form" } };
    const rnd = ctx.rounding;
    return decRnd(fCtx(ctx, x, n), fRnd(rnd, x, n), true);
}

fn un1bare(case: *const Case, pc: ?*DecimalContext, comptime f: anytype) Plan {
    const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
    return dec(f(x), .automatic, false);
}

fn un1bareStyle(case: *const Case, pc: ?*DecimalContext, style: DecimalStyle, check_flags: bool) Plan {
    const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
    return dec(x, style, check_flags);
}

fn roundDir(case: *const Case, pc: ?*DecimalContext, r: Rounding) Plan {
    const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
    return dec(r.roundToIntegral(x), .automatic, false);
}

fn predBare(case: *const Case, pc: ?*DecimalContext, comptime f: anytype) Plan {
    const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
    return .{ .Bool = .{ .value = f(x), .check_flags = false } };
}

/// Evaluate an IEEE compare predicate by deriving it from the three-way result.
fn predCmp(case: *const Case, ctx: *DecimalContext, pc: ?*DecimalContext, signaling: bool) Plan {
    const x = decode(opAt(case, 0), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
    const y = decode(opAt(case, 1), pc) orelse return .{ .Skip = .{ .label = "operand-form" } };
    const c = if (signaling) ctx.comparePartialSignaling(x, y) else ctx.comparePartial(x, y);
    return .{ .Bool = .{ .value = predicateBool(c, case.operation), .check_flags = true } };
}

fn predicateBool(c: DecimalComparison, op: []const u8) bool {
    const A = DecimalComparison.ascending;
    const D = DecimalComparison.descending;
    const E = DecimalComparison.equal;
    const U = DecimalComparison.unordered;
    if (eq(op, "isequal")) return c == E;
    if (eq(op, "isnotequal")) return c != E;
    if (eq(op, "isless") or eq(op, "sig_less")) return c == A;
    if (eq(op, "islessequal") or eq(op, "sig_less_equal")) return (c == A) or (c == E);
    if (eq(op, "isgreater") or eq(op, "sig_greater")) return c == D;
    if (eq(op, "isgreaterequal") or eq(op, "sig_greater_equal")) return (c == D) or (c == E);
    if (eq(op, "isnotgreater") or eq(op, "sig_not_greater")) return c != D;
    if (eq(op, "isnotless") or eq(op, "sig_not_less")) return c != A;
    if (eq(op, "isordered")) return c != U;
    if (eq(op, "isunordered")) return c == U;
    if (eq(op, "islessunordered") or eq(op, "sig_less_unordered")) return (c == A) or (c == U);
    if (eq(op, "isgreaterunordered") or eq(op, "sig_greater_unordered")) return (c == D) or (c == U);
    return false;
}

fn isQuietPredicate(op: []const u8) bool {
    return eq(op, "isequal") or eq(op, "isnotequal") or eq(op, "isgreater") or eq(op, "isgreaterequal") or
        eq(op, "isgreaterunordered") or eq(op, "isless") or eq(op, "islessequal") or eq(op, "islessunordered") or
        eq(op, "isnotgreater") or eq(op, "isnotless") or eq(op, "isordered") or eq(op, "isunordered");
}

fn isSignalingPredicate(op: []const u8) bool {
    return eq(op, "sig_greater") or eq(op, "sig_greater_equal") or eq(op, "sig_greater_unordered") or
        eq(op, "sig_less") or eq(op, "sig_less_equal") or eq(op, "sig_less_unordered") or
        eq(op, "sig_not_greater") or eq(op, "sig_not_less");
}

fn isFormatOp(op: []const u8) bool {
    return eq(op, "tosci") or eq(op, "toeng") or eq(op, "toexp") or eq(op, "toraw") or eq(op, "tointellibbid");
}
// MARK: - Comparison

const Verdict = enum { pass, fail, skip };

fn str(x: Decimal128, style: DecimalStyle, buf: []u8) []const u8 {
    return x.string(style, buf);
}

/// Verify the `_rnd` wrapper matches the `_ctx` wrapper bit-for-bit (they forward
/// to the same core `_rnd_ctxnull` body), then run the usual value/flags check on
/// the `_ctx` result. This validates the flag-free math surface across every port
/// from the shared corpus with no new vectors required.
fn compareDecRnd(case: *const Case, ctx_value: Decimal128, rnd_value: Decimal128, ctx: *DecimalContext, check_flags: bool, out: *Outcome, a: std.mem.Allocator) void {
    if (ctx_value.toBid128() != rnd_value.toBid128()) {
        var rbuf: [96]u8 = undefined;
        finish(case, false, false, ctx, str(rnd_value, .automatic, &rbuf), out, a);
        return;
    }
    compareDec(case, ctx_value, .automatic, ctx, check_flags, out, a);
}

fn compareDec(case: *const Case, actual: Decimal128, style: DecimalStyle, ctx: *DecimalContext, check_flags: bool, out: *Outcome, a: std.mem.Allocator) void {
    if (case.source == .Fptest) {
        compareFptest(case, actual, ctx, check_flags, out, a);
        return;
    }
    if (case.source == .Cairo) {
        compareCairo(case, actual, ctx, out, a);
        return;
    }
    const expected = stripQuotes(case.result);
    var abuf: [96]u8 = undefined;
    var ebuf: [96]u8 = undefined;

    var value_ok = false;
    if ((expected.len > 0) and ((expected[0] == '#') or (expected[0] == '['))) {
        // Hex result: compare by canonical *value* via the canonical BID pattern.
        var want = decode(expected, null) orelse {
            out.skip(a, "result-form");
            return;
        };
        if (case.source == .Intel) {
            // Intel's first-NaN-wins payload and min/max Number cohort picks →
            // the library's, exactly as the core runner rewrites them.
            var operands: [3]u128 = undefined;
            var i: usize = 0;
            while (i < case.operands.len) : (i += 1) {
                const v = decode(opAt(case, i), null) orelse {
                    out.skip(a, "operand-form");
                    return;
                };
                operands[i] = v.toBid128();
            }
            want = Decimal128.fromBid128(coreGate.intelPublicExpected(case.operation, operands[0..case.operands.len], want.toBid128()));
        }
        value_ok = (actual.toBid128() == want.toBid128());
    } else if (eq(expected, "Q")) {
        value_ok = actual.isNaN() and !actual.isSignalingNaN();
    } else if (eq(expected, "S")) {
        value_ok = actual.isSignalingNaN();
    } else if (std.mem.eql(u8, str(actual, style, &abuf), expected)) {
        value_ok = true;
    } else if (isFormatOp(case.operation)) {
        value_ok = false; // for a format op the rendered text IS the thing under test
    } else if (Decimal128.parse(expected)) |parsed| {
        // Cohort fallback (value-exact, spelling-agnostic).
        value_ok = std.mem.eql(u8, str(parsed, .coefficientExponent, &ebuf), str(actual, .coefficientExponent, &abuf));
    } else {
        value_ok = false;
    }

    finish(case, value_ok, check_flags, ctx, str(actual, style, &abuf), out, a);
}

/// Cairo results are cohort-exact: compare the BID128 pattern against the core
/// runner's decode of the expected, and every flag including `u`
/// (CairoVectorsWorkOrder.md C-6, D-2 (a)). A trap column or `#` result is a
/// failure (C-3), as in the core runner.
fn compareCairo(case: *const Case, actual: Decimal128, ctx: *DecimalContext, out: *Outcome, a: std.mem.Allocator) void {
    var abuf: [96]u8 = undefined;
    const quirk = coreGate.cairoQuirk(case);
    const value_ok = (quirk == null) and (actual.toBid128() == coreGate.cairoExpectedBid128(case.result));
    const repr = if (quirk) |q| std.fmt.allocPrint(a, "{s} [{s}]", .{ str(actual, .coefficientExponent, &abuf), q }) catch "?" else str(actual, .coefficientExponent, &abuf);
    finish(case, value_ok, true, ctx, repr, out, a);
}

fn compareFptest(case: *const Case, actual: Decimal128, ctx: *DecimalContext, check_flags: bool, out: *Outcome, a: std.mem.Allocator) void {
    const exp = stripQuotes(case.result);
    var abuf: [96]u8 = undefined;
    var cbuf: [96]u8 = undefined;
    var value_ok = false;
    if (eq(exp, "#")) {
        value_ok = true; // `#` = any value; flags still checked
    } else if ((exp.len > 0) and (exp[0] == 'Q')) {
        value_ok = actual.isNaN() and !actual.isSignalingNaN();
    } else if ((exp.len > 0) and (exp[0] == 'S')) {
        value_ok = actual.isSignalingNaN();
    } else if (eq(exp, "+inf")) {
        value_ok = actual.isInfinite() and !actual.isSignNegative();
    } else if (eq(exp, "-inf")) {
        value_ok = actual.isInfinite() and actual.isSignNegative();
    } else {
        value_ok = std.mem.eql(u8, fptestToCoefExp(exp, &cbuf), str(actual, .coefficientExponent, &abuf));
    }
    // Trap-enabled overflow/underflow line: the expected value is the 1985 trap
    // handler's (exponent offset by ±9216). Un-wrap it with the core runner's
    // un-wrap, assert the value, and skip the flag check (trapped flags follow
    // 1985 conventions) — exactly as the core runner does.
    if (!value_ok and !eq(exp, "#") and (case.traps.len != 0)) {
        if (Decimal128.parse(fptestToCoefExp(exp, &cbuf))) |want| {
            const overflowed = ctx.raisedFlags().contains(DecimalFlags.overflow);
            if (coreGate.trapUnwrapPublic(case, actual.toBid128(), want.toBid128(), overflowed)) |unwrapped| {
                finish(case, unwrapped == actual.toBid128(), false, ctx, str(actual, .coefficientExponent, &abuf), out, a);
                return;
            }
        }
    }
    finish(case, value_ok, check_flags, ctx, str(actual, .coefficientExponent, &abuf), out, a);
}

/// fptest finite result `+coeff e exp` → our `.coefficientExponent` spelling.
fn fptestToCoefExp(s: []const u8, buf: []u8) []const u8 {
    var n: usize = 0;
    // uppercase + strip a leading '+'
    var i: usize = 0;
    if ((s.len > 0) and (s[0] == '+')) i = 1;
    while (i < s.len) : (i += 1) {
        buf[n] = std.ascii.toUpper(s[i]);
        n += 1;
    }
    // ensure the exponent has an explicit sign after 'E'
    var j: usize = 0;
    while (j < n) : (j += 1) {
        if (buf[j] == 'E') {
            const after = j + 1;
            if (after < n) {
                const nx = buf[after];
                if ((nx != '-') and (nx != '+')) {
                    // insert '+' at `after`
                    var k: usize = n;
                    while (k > after) : (k -= 1) buf[k] = buf[k - 1];
                    buf[after] = '+';
                    n += 1;
                }
            }
            break;
        }
    }
    return buf[0..n];
}

fn compareCmp(case: *const Case, actual: DecimalComparison, ctx: *DecimalContext, check_flags: bool, out: *Outcome, a: std.mem.Allocator) void {
    const exp = stripQuotes(case.result);
    var want: DecimalComparison = undefined;
    if (eq(exp, "-1")) {
        want = .ascending;
    } else if (eq(exp, "0")) {
        want = .equal;
    } else if (eq(exp, "1")) {
        want = .descending;
    } else if (containsNan(exp) or ((exp.len > 0) and (exp[0] == 'Q'))) {
        want = .unordered;
    } else if ((exp.len > 0) and (exp[0] == '#')) {
        // dqCanonical spells the result as a DPD bit pattern (-1, 0, 1, or a
        // NaN): decode and classify by NaN / zero / sign, as the core does.
        const u = cse.dpd128ParseDecTestHex(exp) orelse {
            out.skip(a, std.fmt.allocPrint(a, "cmp-result:{s}", .{exp}) catch @panic("oom"));
            return;
        };
        const dv = Decimal128.fromDpd128(u.v);
        if (dv.isNaN()) {
            want = .unordered;
        } else if (dv.isZero()) {
            want = .equal;
        } else if (dv.isSignNegative()) {
            want = .ascending;
        } else {
            want = .descending;
        }
    } else {
        out.skip(a, std.fmt.allocPrint(a, "cmp-result:{s}", .{exp}) catch @panic("oom"));
        return;
    }
    finish(case, actual == want, check_flags, ctx, @tagName(actual), out, a);
}

fn containsNan(s: []const u8) bool {
    var buf: [8]u8 = undefined;
    if (s.len < 3) return false;
    var i: usize = 0;
    while (i + 3 <= s.len) : (i += 1) {
        buf[0] = std.ascii.toUpper(s[i]);
        buf[1] = std.ascii.toUpper(s[i + 1]);
        buf[2] = std.ascii.toUpper(s[i + 2]);
        if (std.mem.eql(u8, buf[0..3], "NAN")) return true;
    }
    return false;
}

fn compareInt(case: *const Case, actual: i64, ctx: *DecimalContext, check_flags: bool, unsigned: bool, out: *Outcome, a: std.mem.Allocator) void {
    const exp = stripQuotes(case.result);
    // Unsigned expecteds can reach 2^64-1 (and Intel's 2^63 invalid sentinel), so
    // parse them as u64 and carry the bit pattern; signed as i64.
    const invalid = std.mem.indexOfScalar(u8, case.expected_flags, 'i') != null;
    const want: i64 = if (unsigned) blk: {
        // Intel writes its 2^63 invalid sentinel signed (-9223372036854775808),
        // which isn't a u64; once `i` is expected the value is don't-care.
        const v = std.fmt.parseInt(u64, exp, 10) catch {
            if (invalid) break :blk 0;
            out.skip(a, std.fmt.allocPrint(a, "uint-result:{s}", .{exp}) catch @panic("oom"));
            return;
        };
        break :blk @bitCast(v);
    } else std.fmt.parseInt(i64, exp, 10) catch {
        out.skip(a, std.fmt.allocPrint(a, "int-result:{s}", .{exp}) catch @panic("oom"));
        return;
    };
    // Invalid conversion returns an unspecified sentinel (our core: 0 unsigned /
    // Int64.min signed; Intel: 2^63); only the flag matters there.
    const value_ok = invalid or (actual == want);
    var b: [32]u8 = undefined;
    const repr = if (unsigned)
        std.fmt.bufPrint(&b, "{d}", .{@as(u64, @bitCast(actual))}) catch "?"
    else
        std.fmt.bufPrint(&b, "{d}", .{actual}) catch "?";
    finish(case, value_ok, check_flags, ctx, repr, out, a);
}

fn compareBool(case: *const Case, actual: bool, ctx: *DecimalContext, check_flags: bool, out: *Outcome, a: std.mem.Allocator) void {
    const exp = stripQuotes(case.result);
    var want: bool = undefined;
    if (eq(exp, "1")) {
        want = true;
    } else if (eq(exp, "0")) {
        want = false;
    } else {
        out.skip(a, std.fmt.allocPrint(a, "bool-result:{s}", .{exp}) catch @panic("oom"));
        return;
    }
    finish(case, actual == want, check_flags, ctx, if (actual) "true" else "false", out, a);
}

fn finish(case: *const Case, value_ok: bool, check_flags: bool, ctx: *DecimalContext, got_repr: []const u8, out: *Outcome, a: std.mem.Allocator) void {
    const flags_ok = !check_flags or flagsMatch(case, ctx);
    if (value_ok and flags_ok) {
        out.passed += 1;
        return;
    }
    out.failed += 1;
    if (out.failures.items.len < FAILURE_CAP) {
        var fb: [8]u8 = undefined;
        const got_flags = flagLetters(ctx.raisedFlags(), &fb);
        const line = std.fmt.allocPrint(a, "[{s}] {s}: {s}\n  value got {s} want {s} ok={} | flags got '{s}' want '{s}' ok={}", .{
            @tagName(case.source), case.operation, case.text, got_repr, case.result, value_ok, got_flags, case.expected_flags, flags_ok,
        }) catch "?";
        out.failures.append(a, line) catch {};
    }
}

// MARK: - Flags

fn flagsMatch(case: *const Case, ctx: *DecimalContext) bool {
    var expected = flagsFromLetters(case.expected_flags);
    var got = ctx.raisedFlags();
    // fptest accommodates a tininess (underflow) divergence: strip `u` both
    // sides — but, as the core runner does, a `u` we raise that fptest doesn't
    // expect is a mismatch.
    if (case.source == .Fptest) {
        if (got.contains(DecimalFlags.underflow) and !expected.contains(DecimalFlags.underflow)) return false;
        expected = expected.subtracting(DecimalFlags.underflow);
        got = got.subtracting(DecimalFlags.underflow);
    }
    return got.eql(expected);
}

fn flagLetters(f: DecimalFlags, out: []u8) []const u8 {
    var n: usize = 0;
    if (f.contains(DecimalFlags.inexact)) {
        out[n] = 'x';
        n += 1;
    }
    if (f.contains(DecimalFlags.underflow)) {
        out[n] = 'u';
        n += 1;
    }
    if (f.contains(DecimalFlags.overflow)) {
        out[n] = 'o';
        n += 1;
    }
    if (f.contains(DecimalFlags.divisionByZero)) {
        out[n] = 'z';
        n += 1;
    }
    if (f.contains(DecimalFlags.invalidOperation)) {
        out[n] = 'i';
        n += 1;
    }
    return out[0..n];
}

fn flagsFromLetters(letters: []const u8) DecimalFlags {
    var f = DecimalFlags.none;
    for (letters) |ch| {
        const bit = switch (ch) {
            'x' => DecimalFlags.inexact,
            'u' => DecimalFlags.underflow,
            'o' => DecimalFlags.overflow,
            'z' => DecimalFlags.divisionByZero,
            'i' => DecimalFlags.invalidOperation,
            else => DecimalFlags.none,
        };
        f = f.unionWith(bit);
    }
    return f;
}

// MARK: - Run

fn evaluate(case: *const Case, out: *Outcome, a: std.mem.Allocator) void {
    // The shared per-line skips (resources/rosetta/<source>.skip), the same ones
    // the core runner applies, counted by reason tag.
    if (shared.skipTag(case)) |tag| {
        out.skip(a, tag);
        return;
    }

    var ctx = DecimalContext.init(Rounding.fromCore(case.rounding));
    // Direction-fixed convertToInteger ops carry rounding in the op name.
    if (toInt64Direction(case.operation)) |d| {
        ctx.setRounding(d);
    } else if (toUInt64Direction(case.operation)) |d| {
        ctx.setRounding(d);
    }

    switch (plan(case, &ctx)) {
        .Skip => |why| {
            const reason = if (why.detail.len == 0) why.label else std.fmt.allocPrint(a, "{s}:{s}", .{ why.label, why.detail }) catch @panic("oom");
            out.skip(a, reason);
        },
        .Dec => |p| compareDec(case, p.value, p.style, &ctx, p.check_flags, out, a),
        .DecRnd => |p| compareDecRnd(case, p.ctx_value, p.rnd_value, &ctx, p.check_flags, out, a),
        .Bool => |p| compareBool(case, p.value, &ctx, p.check_flags, out, a),
        .Cmp => |p| compareCmp(case, p.value, &ctx, p.check_flags, out, a),
        .Int => |p| compareInt(case, p.value, &ctx, p.check_flags, p.unsigned, out, a),
        .Pass => out.passed += 1,
        .Fail => |msg| {
            out.failed += 1;
            if (out.failures.items.len < FAILURE_CAP) {
                out.failures.append(a, std.fmt.allocPrint(a, "[{s}] {s}: {s}\n  {s}", .{ @tagName(case.source), case.operation, case.text, msg }) catch "?") catch {};
            }
        },
    }
}

/// The wrapper runner over one source: every file the shared data selects,
/// reported and checked (report.zig). Native has no source total (R-4), and a
/// native line the wrapper skips is a failure: it exists to be run
/// (D48ZigWorkOrder.md Z-10).
pub fn runSource(source: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    const io = threaded.io();

    var rep = report.Report.init(a, "wrapper", source);
    const is_native = std.mem.eql(u8, source, "native");
    const files = if (is_native) native_corpus.selection(a, io, shared.CORPUS_DIR, "wrapper").run.items else shared.files(source);
    for (files) |file| {
        var out = Outcome{};
        if (std.mem.eql(u8, source, "cairo")) {
            runCairoFile(a, io, file, &out);
            rep.file(file, out.passed, out.skipped, out.failed, &out.reasons, out.failures.items);
            continue;
        }
        for (report.cases(a, io, "wrapper", source, file)) |*case| {
            const skipped0 = out.skipped;
            evaluate(case, &out, a);
            if (is_native and out.skipped != skipped0) {
                out.unskip();
                out.failed += 1;
                if (out.failures.items.len < FAILURE_CAP) {
                    out.failures.append(a, std.fmt.allocPrint(a, "[Native] {s}: {s}\n  the wrapper runner skipped this line", .{ case.operation, case.text }) catch "?") catch {};
                }
            }
        }
        rep.file(file, out.passed, out.skipped, out.failed, &out.reasons, out.failures.items);
    }
    if (!is_native) rep.finish();
    try rep.check();
}

/// One cairo file, parsed and run a batch at a time in a per-batch arena
/// (report.CairoReader); counts, skip reasons and the capped failures are kept
/// in `a`.
fn runCairoFile(a: std.mem.Allocator, io: std.Io, file: []const u8, out: *Outcome) void {
    var rd = report.CairoReader.init(a, io, "wrapper", file);
    var batch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer batch.deinit();
    while (rd.next(batch.allocator())) |batch_cases| {
        const ba = batch.allocator();
        var bo = Outcome{};
        for (batch_cases) |*case| evaluate(case, &bo, ba);
        out.passed += bo.passed;
        out.skipped += bo.skipped;
        out.failed += bo.failed;
        var it = bo.reasons.iterator();
        while (it.next()) |e| {
            const gop = out.reasons.getOrPut(a, a.dupe(u8, e.key_ptr.*) catch @panic("oom")) catch @panic("oom");
            if (!gop.found_existing) gop.value_ptr.* = 0;
            gop.value_ptr.* += e.value_ptr.*;
        }
        for (bo.failures.items) |f| {
            if (out.failures.items.len < FAILURE_CAP) out.failures.append(a, a.dupe(u8, f) catch "?") catch {};
        }
        _ = batch.reset(.retain_capacity);
    }
}

/// The native files this runner runs (native.index minus native.exclude) are
/// exactly expected.tsv's native rows.
pub fn nativeSelection() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    var rep = report.Report.init(a, "wrapper", "native");
    rep.checkRows(native_corpus.selection(a, threaded.io(), shared.CORPUS_DIR, "wrapper").run.items);
    try rep.checkRowsOnly();
}
