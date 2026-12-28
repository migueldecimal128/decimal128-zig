// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Rosetta dispatch + reconciliation over the implemented d128 op surface, shared
//! by the dectest / fptest / intel / native corpora. Ported from the Rust
//! value-return-arm harness (dispatch.rs). This is the internal (core-level)
//! conformance gate: operands are decoded per-source dialect, the op runs on the
//! d128_* engine, and observed vs expected is reconciled by kind + flags.

const std = @import("std");
const cse = @import("case.zig");
const Case = cse.Case;
const Source = cse.Source;
const parsers = @import("parsers.zig");
const native_corpus = @import("native_corpus.zig");

const Round = @import("../round.zig").Round;
const ctxm = @import("../context.zig");
const Context = ctxm.Context;
const Flags = @import("../flags.zig").Flags;
const D128 = @import("../d128.zig").D128;
const d = @import("../d128.zig");
const nc = @import("../d128_non_computational.zig");
const add = @import("../d128_arith_add.zig");
const sub = @import("../d128_arith_sub.zig");
const muls = @import("../d128_arith_mul.zig");
const divs = @import("../d128_arith_div.zig");
const fmas = @import("../d128_arith_fma.zig");
const cmp = @import("../d128_arith_compare.zig");
const sqrtm = @import("../d128_sqrt.zig");
const expm = @import("../d128_exp.zig");
const logm = @import("../d128_log.zig");
const lp1m = @import("../d128_logp1_expm1.zig");
const powm = @import("../d128_pow.zig");
const powrm = @import("../d128_powr.zig");
const hypotm = @import("../d128_hypot.zig");
const rsqrtm = @import("../d128_rsqrt.zig");
const pownm = @import("../d128_pown.zig");
const rootnm = @import("../d128_rootn.zig");
const compoundm = @import("../d128_compound.zig");
const printm = @import("../d128_print.zig");
const parsem = @import("../d128_parse.zig");
const bidm = @import("../d128_codec_bid.zig");
const dpdm = @import("../d128_codec_dpd.zig");
const lsm = @import("../d128_logb_scaleb.zig");
const nud = @import("../d128_next_up_down.zig");
const toint = @import("../d128_to_integral.zig");
const mmx = @import("../d128_min_max.zig");
const mmxctx = @import("../d128_ctx_min_max.zig");
const tord = @import("../d128_total_order.zig");
const stripm = @import("../d128_strip_trailing_zeros.zig");
const c754 = @import("../comparison754.zig");

const INT64_MIN: i64 = std.math.minInt(i64);
const INT32_MIN: i64 = std.math.minInt(i32);

// MARK: - Val

const ValKind = enum { Dec, Cmp, Int, Bool, Str };
const Val = union(ValKind) {
    Dec: D128,
    Cmp: i64,
    Int: i64,
    Bool: bool,
    Str: []const u8,

    fn equals(self: Val, other: Val) bool {
        return switch (self) {
            .Dec => |a| (other == .Dec) and d.d128_bitwiseEQ(a, other.Dec),
            .Cmp => |a| (other == .Cmp) and (a == other.Cmp),
            .Int => |a| (other == .Int) and (a == other.Int),
            .Bool => |a| (other == .Bool) and (a == other.Bool),
            .Str => |a| (other == .Str) and std.mem.eql(u8, a, other.Str),
        };
    }
};

fn valStr(a: std.mem.Allocator, v: Val) []const u8 {
    return switch (v) {
        .Dec => |dd| fmtDec(a, dd),
        .Cmp => |c| std.fmt.allocPrint(a, "cmp({d})", .{c}) catch "?",
        .Int => |n| std.fmt.allocPrint(a, "{d}", .{n}) catch "?",
        .Bool => |b| if (b) "true" else "false",
        .Str => |s| s,
    };
}
fn fmtDec(a: std.mem.Allocator, x: D128) []const u8 {
    var buf: [64]u8 = undefined;
    const n = printm.d128_format(x, printm.FORMAT_COEFFICIENT_QEXP, &buf);
    return a.dupe(u8, buf[0..@intCast(n)]) catch "?";
}
fn fmtStyle(a: std.mem.Allocator, x: D128, style: i64) []const u8 {
    var buf: [64]u8 = undefined;
    const n = printm.d128_format(x, style, &buf);
    return a.dupe(u8, buf[0..@intCast(n)]) catch "?";
}

// MARK: - Operand / expected decode (per-source dialect)

fn parseOrNaNctx(s: []const u8, ctx: *Context) D128 {
    var v: D128 = undefined;
    if (parsem.d128_parse_ctx(s, ctx, &v)) return v;
    return d.D128_QNAN0;
}
fn parseOrNaN(s: []const u8) D128 {
    return parsem.d128_parseOrNaN(s);
}

fn decodeFptest(s: []const u8) D128 {
    if (std.mem.eql(u8, s, "Q")) return d.D128_QNAN0;
    if (std.mem.eql(u8, s, "S")) return d.D128_SNAN0;
    return parseOrNaN(s);
}
fn decodeIntel(s: []const u8) D128 {
    if (s.len > 0 and s[0] == '[') {
        return bidm.d128_from_bid128(cse.bid128ParseIntelHex(s) orelse @panic("bid128 hex"));
    }
    return parseOrNaN(s);
}
fn decodeNative(s: []const u8) D128 {
    if (std.mem.eql(u8, s, "Q")) return d.D128_QNAN0;
    if (std.mem.eql(u8, s, "S")) return d.D128_SNAN0;
    if (s.len > 0 and s[0] == '#') return dpdm.d128_from_dpd128(cse.dpd128ParseDecTestHex(s) orelse @panic("native DPD"));
    if (s.len > 0 and s[0] == '[') return bidm.d128_from_bid128(cse.bid128ParseIntelHex(s) orelse @panic("native bid"));
    return parseOrNaN(s);
}
fn decodeOperand(s: []const u8, source: Source, ctx: *Context) D128 {
    return switch (source) {
        .Dectest => if (s.len > 0 and s[0] == '#') dpdm.d128_from_dpd128(cse.dpd128ParseDecTestHex(s) orelse @panic("DPD")) else parseOrNaNctx(s, ctx),
        .Fptest, .Cairo => decodeFptest(s),
        .Intel => decodeIntel(s),
        .Native => decodeNative(s),
    };
}
fn decodeExpectedDec(s: []const u8, source: Source) D128 {
    return switch (source) {
        .Dectest => blk: {
            if (s.len > 0 and s[0] == '#') break :blk dpdm.d128_from_dpd128(cse.dpd128ParseDecTestHex(s) orelse @panic("DPD exp"));
            var fl = Flags.new();
            var throwaway = Context.make(Round.ROUND_TIES_TO_EVEN, &fl);
            break :blk parseOrNaNctx(s, &throwaway);
        },
        .Fptest, .Cairo => decodeFptest(s),
        .Intel => decodeIntel(s),
        .Native => decodeNative(s),
    };
}

// MARK: - Intel expectation-normalize

/// The same Intel rewrites for the public-API (wrapper) runner
/// (WrapperIntelNormalizeWorkOrder.md WN-2). Values cross the boundary through
/// the public BID interchange encoding; only the *expected* value changes.
/// Chosen by arity and op exactly as the core dispatch does: binary → NaN
/// payload (then `intelNumber` for the min/max Number forms), ternary (fma) →
/// ternary NaN payload.
pub fn intelPublicExpected(op: []const u8, operands: []const u128, expected: u128) u128 {
    const exp = bidm.d128_from_bid128(.{ .v = expected });
    var r = exp;
    if (operands.len == 2) {
        const x = bidm.d128_from_bid128(.{ .v = operands[0] });
        const y = bidm.d128_from_bid128(.{ .v = operands[1] });
        r = intelNanBinary(x, y, exp);
        if (std.mem.eql(u8, op, "max") or std.mem.eql(u8, op, "maxmag")) {
            r = intelNumber(x, y, r, true);
        } else if (std.mem.eql(u8, op, "min") or std.mem.eql(u8, op, "minmag")) {
            r = intelNumber(x, y, r, false);
        }
    } else if (operands.len == 3) {
        const x = bidm.d128_from_bid128(.{ .v = operands[0] });
        const y = bidm.d128_from_bid128(.{ .v = operands[1] });
        const z = bidm.d128_from_bid128(.{ .v = operands[2] });
        r = intelNanTernary(x, y, z, exp);
    }
    return bidm.d128_to_bid128(r).v;
}

pub fn intelNanBinary(op1: D128, op2: D128, expected: D128) D128 {
    if (!(d.d128_isNaN(expected) and d.d128_isNaN(op1) and d.d128_isNaN(op2))) return expected;
    const intel_choice = d.d128_quieted(op1);
    if (!d.d128_bitwiseEQ(expected, intel_choice)) return expected;
    if (d.d128_isSignaling(op1)) return d.d128_quieted(op1);
    if (d.d128_isSignaling(op2)) return d.d128_quieted(op2);
    return d.d128_quieted(op1);
}
pub fn intelNanTernary(op1: D128, op2: D128, op3: D128, expected: D128) D128 {
    if (!d.d128_isNaN(expected)) return expected;
    if (!(d.d128_isNaN(op1) or d.d128_isNaN(op2) or d.d128_isNaN(op3))) return expected;
    var src = op3;
    if (d.d128_isNaN(op2)) src = op2;
    if (d.d128_isNaN(op1)) src = op1;
    if (!d.d128_bitwiseEQ(expected, d.d128_quieted(src))) return expected;
    if (d.d128_isSignaling(op1)) return d.d128_quieted(op1);
    if (d.d128_isSignaling(op2)) return d.d128_quieted(op2);
    if (d.d128_isSignaling(op3)) return d.d128_quieted(op3);
    if (d.d128_isNaN(op1)) return d.d128_quieted(op1);
    if (d.d128_isNaN(op2)) return d.d128_quieted(op2);
    return d.d128_quieted(op3);
}
pub fn intelNumber(op1: D128, op2: D128, expected: D128, is_max: bool) D128 {
    const x_nan = d.d128_isNaN(op1);
    const y_nan = d.d128_isNaN(op2);
    if ((x_nan != y_nan) and d.d128_isNaN(expected)) {
        if (x_nan and d.d128_isSignaling(op1)) return op2;
        if (y_nan and d.d128_isSignaling(op2)) return op1;
    }
    const zero = d.d128_fromInt64(0);
    if (!x_nan and !y_nan and (cmp.d128_cmp754Quiet(op1, op2) == c754.CMP754_EQ) and
        (cmp.d128_cmp754Quiet(op1, zero) != c754.CMP754_EQ) and !d.d128_bitwiseEQ(op1, op2))
    {
        const negative = cmp.d128_cmp754Quiet(op1, zero) == c754.CMP754_LT;
        const want_larger_exponent = if (is_max) !negative else negative;
        const e1 = lsm.d128_quantumInt_ctxnull(op1, null);
        const e2 = lsm.d128_quantumInt_ctxnull(op2, null);
        const keep_first = if (want_larger_exponent) (e1 >= e2) else (e1 <= e2);
        return if (keep_first) op1 else op2;
    }
    return expected;
}

fn parseCmp(s: []const u8) i64 {
    const t = std.mem.trim(u8, s, " \t\r\n");
    if (t.len > 0 and t[0] == '#') {
        const dd = decodeExpectedDec(t, .Dectest);
        if (d.d128_isNaN(dd)) return c754.CMP754_UNORDERED;
        if (d.d128_isZero(dd)) return c754.CMP754_EQ;
        return if (d.d128_isSignMinus(dd)) c754.CMP754_LT else c754.CMP754_GT;
    }
    if (std.mem.eql(u8, t, "-1")) return c754.CMP754_LT;
    if (std.mem.eql(u8, t, "0")) return c754.CMP754_EQ;
    if (std.mem.eql(u8, t, "1")) return c754.CMP754_GT;
    return c754.CMP754_UNORDERED;
}
fn intExpected(case: *const Case) i64 {
    return std.fmt.parseInt(i64, case.result, 10) catch INT64_MIN;
}
fn parseIntArg(s: []const u8) i64 {
    return std.fmt.parseInt(i64, s, 10) catch 0;
}

const Dispatched = struct { observed: Val, expected: Val, value_only: bool };

fn dispatch(case: *const Case, ctx: *Context) ?Dispatched {
    const op = case.operation;
    const src = case.source;
    const decOp = struct {
        fn f(cs: *const Case) Val {
            return .{ .Dec = decodeExpectedDec(cs.result, cs.source) };
        }
    }.f;

    // Unary D128 no-ctx (value-only)
    if (eq(op, "abs") or eq(op, "copyabs")) return unaryDec(nc.d128_abs, case, ctx, decOp(case), true);
    if (eq(op, "minus") or eq(op, "copynegate")) return unaryDec(nc.d128_negate, case, ctx, decOp(case), true);
    if (eq(op, "copy")) return unaryDec(nc.d128_copy, case, ctx, decOp(case), true);
    if (eq(op, "reduce")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        return .{ .observed = .{ .Dec = stripm.d128_stripTrailingZeros(x, 99) }, .expected = decOp(case), .value_only = true };
    }
    if (eq(op, "apply")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        return .{ .observed = .{ .Dec = x }, .expected = decOp(case), .value_only = true };
    }
    if (eq(op, "copysign")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        const y = decodeOperand(case.operands[1], src, ctx);
        return .{ .observed = .{ .Dec = nc.d128_copySign(x, y) }, .expected = decOp(case), .value_only = true };
    }

    // Arithmetic (flags checked), with Intel NaN-payload rewrite on the expected.
    if (eq(op, "add")) return binDec(add.d128_add_ctx, case, ctx, true);
    if (eq(op, "subtract")) return binDec(sub.d128_subtract_ctx, case, ctx, true);
    if (eq(op, "multiply")) return binDec(muls.d128_multiply_ctx, case, ctx, true);
    if (eq(op, "divide")) return binDec(divs.d128_divide_ctx, case, ctx, true);
    if (eq(op, "fma")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        const y = decodeOperand(case.operands[1], src, ctx);
        const z = decodeOperand(case.operands[2], src, ctx);
        var exp = decodeExpectedDec(case.result, src);
        if (src == .Intel) exp = intelNanTernary(x, y, z, exp);
        return .{ .observed = .{ .Dec = fmas.d128_fma_ctx(x, y, z, ctx) }, .expected = .{ .Dec = exp }, .value_only = false };
    }
    if (eq(op, "fms")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        const y = decodeOperand(case.operands[1], src, ctx);
        const z = fmsAddend(decodeOperand(case.operands[2], src, ctx));
        const exp = decodeExpectedDec(case.result, src);
        return .{ .observed = .{ .Dec = fmas.d128_fma_ctx(x, y, z, ctx) }, .expected = .{ .Dec = exp }, .value_only = false };
    }
    if (eq(op, "sqrt")) return unaryDecCtx(sqrtm.d128_sqrt_ctx, case, ctx, decOp(case), false);
    if (eq(op, "exp10")) return unaryDecCtx(expm.d128_exp10_ctx, case, ctx, decOp(case), false);
    if (eq(op, "exp")) return unaryDecCtx(expm.d128_exp_ctx, case, ctx, decOp(case), false);
    if (eq(op, "log")) return unaryDecCtx(logm.d128_log_ctx, case, ctx, decOp(case), false);
    if (eq(op, "log10")) return unaryDecCtx(logm.d128_log10_ctx, case, ctx, decOp(case), false);
    if (eq(op, "logp1")) return unaryDecCtx(lp1m.d128_logp1_ctx, case, ctx, decOp(case), false);
    if (eq(op, "log2p1")) return unaryDecCtx(lp1m.d128_log2p1_ctx, case, ctx, decOp(case), false);
    if (eq(op, "log10p1")) return unaryDecCtx(lp1m.d128_log10p1_ctx, case, ctx, decOp(case), false);
    if (eq(op, "expm1")) return unaryDecCtx(lp1m.d128_expm1_ctx, case, ctx, decOp(case), false);
    if (eq(op, "exp10m1")) return unaryDecCtx(lp1m.d128_exp10m1_ctx, case, ctx, decOp(case), false);
    if (eq(op, "exp2")) return unaryDecCtx(expm.d128_exp2_ctx, case, ctx, decOp(case), false);
    if (eq(op, "exp2m1")) return unaryDecCtx(lp1m.d128_exp2m1_ctx, case, ctx, decOp(case), false);
    if (eq(op, "log2")) return unaryDecCtx(logm.d128_log2_ctx, case, ctx, decOp(case), false);
    if (eq(op, "rSqrt")) return unaryDecCtx(rsqrtm.d128_rSqrt_ctx, case, ctx, decOp(case), false);
    if (eq(op, "square")) return unaryDecCtx(muls.d128_square_ctx, case, ctx, decOp(case), false);

    // decimal64 -> decimal128 widening decode (exact; a strict subset, so never
    // rounds/signals). Operand 0 is a 16-hex bid64/dpd64 word, parsed
    // op-specifically (NOT the generic 32-hex operand decoder); bitwise compare,
    // no flags.
    if (eq(op, "from_bid64")) {
        const word = cse.decimal64Hex(case.operands[0]) orelse return null;
        return .{ .observed = .{ .Dec = bidm.d128_from_bid64(word) }, .expected = decOp(case), .value_only = true };
    }
    if (eq(op, "from_dpd64")) {
        const word = cse.decimal64Hex(case.operands[0]) orelse return null;
        return .{ .observed = .{ .Dec = dpdm.d128_from_dpd64(word) }, .expected = decOp(case), .value_only = true };
    }

    // decimal character sequence -> decimal128 (strict, failable parse). Native
    // only. Operand 0 is the RAW string taken verbatim (NOT the dialect decoder —
    // a failure operand is deliberately un-parseable). Rounding ignored, no flags.
    // A `FAIL` result asserts the parser REJECTS the input: observed = did-parse-
    // succeed, expected = false. Otherwise the parsed value is bitwise-compared
    // against the decoded expected (an impossible failure poisons with sNaN0).
    if (eq(op, "parse")) {
        var pv: D128 = undefined;
        const ok = parsem.d128_parse(case.operands[0], &pv);
        if (eqStr(case.result, "FAIL")) {
            return .{ .observed = .{ .Bool = ok }, .expected = .{ .Bool = eqStr(case.result, "1") }, .value_only = false };
        }
        return .{ .observed = .{ .Dec = if (ok) pv else d.D128_SNAN0 }, .expected = decOp(case), .value_only = true };
    }

    // Compare → code
    if (eq(op, "compare")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        const y = decodeOperand(case.operands[1], src, ctx);
        return .{ .observed = .{ .Cmp = cmp.d128_cmp754Quiet_ctx(x, y, ctx) }, .expected = .{ .Cmp = parseCmp(case.result) }, .value_only = false };
    }
    if (eq(op, "comparesig")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        const y = decodeOperand(case.operands[1], src, ctx);
        return .{ .observed = .{ .Cmp = cmp.d128_cmp754Signaling_ctx(x, y, ctx) }, .expected = .{ .Cmp = parseCmp(case.result) }, .value_only = false };
    }

    // String formatting
    if (eq(op, "tosci")) return strFmt(printm.FORMAT_AUTO, case, ctx);
    if (eq(op, "toeng")) return strFmt(printm.FORMAT_ENGINEERING, case, ctx);
    if (eq(op, "toexp")) return strFmt(printm.FORMAT_EXPONENTIAL, case, ctx);
    if (eq(op, "toraw")) return strFmt(printm.FORMAT_COEFFICIENT_QEXP, case, ctx);
    if (eq(op, "tointellibbid")) return strFmt(printm.FORMAT_INTEL_LIBBID, case, ctx);

    // Unary D128 ctx, value-only
    if (eq(op, "logb")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        return .{ .observed = .{ .Dec = lsm.d128_logB_ctxnull(x, ctx) }, .expected = decOp(case), .value_only = true };
    }
    if (eq(op, "nextplus")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        return .{ .observed = .{ .Dec = nud.d128_nextUp_ctxnull(x, ctx) }, .expected = decOp(case), .value_only = true };
    }
    if (eq(op, "nextminus")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        return .{ .observed = .{ .Dec = nud.d128_nextDown_ctxnull(x, ctx) }, .expected = decOp(case), .value_only = true };
    }
    if (eq(op, "scaleb")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        const n = parseIntArg(case.operands[1]);
        return .{ .observed = .{ .Dec = lsm.d128_scaleB_ctxnull(x, n, ctx) }, .expected = decOp(case), .value_only = true };
    }

    if (eq(op, "tointegralx")) return unaryDecCtx(toint.d128_roundToIntegralSignalInexact, case, ctx, decOp(case), false);
    if (eq(op, "round_integral_nearest_even")) return unaryDecCtx(toint.d128_roundToIntegralTiesToEven_ctx, case, ctx, decOp(case), false);
    if (eq(op, "round_integral_nearest_away")) return unaryDecCtx(toint.d128_roundToIntegralTiesToAway_ctx, case, ctx, decOp(case), false);
    if (eq(op, "round_integral_zero")) return unaryDecCtx(toint.d128_roundToIntegralTowardZero_ctx, case, ctx, decOp(case), false);
    if (eq(op, "round_integral_positive")) return unaryDecCtx(toint.d128_roundToIntegralTowardPositive_ctx, case, ctx, decOp(case), false);
    if (eq(op, "round_integral_negative")) return unaryDecCtx(toint.d128_roundToIntegralTowardNegative_ctx, case, ctx, decOp(case), false);

    if (eq(op, "quantize")) return binDecCtxPlain(lsm.d128_quantize_ctx, case, ctx);
    if (eq(op, "divideint")) return binDec(divs.d128_divideInteger_ctx, case, ctx, true);
    if (eq(op, "remainder")) return binDec(divs.d128_remainderTrunc_ctx, case, ctx, true);
    if (eq(op, "remaindernear")) return binDec(divs.d128_remainderNear_ctx, case, ctx, true);

    if (eq(op, "max")) return numberOp(mmxctx.d128_maximumNumber_ctx, case, ctx, true);
    if (eq(op, "min")) return numberOp(mmxctx.d128_minimumNumber_ctx, case, ctx, false);
    if (eq(op, "maxmag")) return numberOp(mmxctx.d128_maximumMagnitudeNumber_ctx, case, ctx, true);
    if (eq(op, "minmag")) return numberOp(mmxctx.d128_minimumMagnitudeNumber_ctx, case, ctx, false);

    if (eq(op, "comparetotal")) return intBin(tord.d128_cmpTotal, case, ctx, true);
    if (eq(op, "comparetotmag")) return intBin(tord.d128_cmpTotalMag, case, ctx, true);

    // Fixed-direction rounding handled above. min/max NaN-propagating (native).
    if (eq(op, "minimum")) return binDecCtxPlain(mmxctx.d128_minimum_ctx, case, ctx);
    if (eq(op, "maximum")) return binDecCtxPlain(mmxctx.d128_maximum_ctx, case, ctx);
    if (eq(op, "minimummag")) return binDecCtxPlain(mmxctx.d128_minimumMagnitude_ctx, case, ctx);
    if (eq(op, "maximummag")) return binDecCtxPlain(mmxctx.d128_maximumMagnitude_ctx, case, ctx);

    // Unary class predicates → Bool, no ctx
    if (eq(op, "isfinite")) return boolUnary(d.d128_isFinite, case, ctx);
    if (eq(op, "isinf")) return boolUnary(d.d128_isInfinite, case, ctx);
    if (eq(op, "isnan")) return boolUnary(d.d128_isNaN, case, ctx);
    if (eq(op, "isnormal")) return boolUnary(d.d128_isNormal, case, ctx);
    if (eq(op, "issignaling")) return boolUnary(d.d128_isSignaling, case, ctx);
    if (eq(op, "issigned")) return boolUnary(d.d128_isSignMinus, case, ctx);
    if (eq(op, "issubnormal")) return boolUnary(d.d128_isSubnormal, case, ctx);
    if (eq(op, "iszero")) return boolUnary(d.d128_isZero, case, ctx);
    if (eq(op, "isqnan")) return boolUnary(d.d128_isQuietNaN, case, ctx);

    // Range predicates (quiet Bool, no ctx). Native corpus only.
    if (eq(op, "fitsint64")) return boolUnary(toint.d128_fitsInt64, case, ctx);
    if (eq(op, "fitsuint64")) return boolUnary(toint.d128_fitsUInt64, case, ctx);

    // Binary compare predicates → Bool, ctx
    if (eq(op, "isequal")) return boolBin(cmp.d128_isEqual_ctx, case, ctx);
    if (eq(op, "isnotequal")) return boolBin(cmp.d128_isNotEqual_ctx, case, ctx);
    if (eq(op, "isgreater")) return boolBin(cmp.d128_isGreater_ctx, case, ctx);
    if (eq(op, "isgreaterequal")) return boolBin(cmp.d128_isGreaterEqual_ctx, case, ctx);
    if (eq(op, "isgreaterunordered")) return boolBin(cmp.d128_isGreaterUnordered_ctx, case, ctx);
    if (eq(op, "isless")) return boolBin(cmp.d128_isLess_ctx, case, ctx);
    if (eq(op, "islessequal")) return boolBin(cmp.d128_isLessEqual_ctx, case, ctx);
    if (eq(op, "islessunordered")) return boolBin(cmp.d128_isLessUnordered_ctx, case, ctx);
    if (eq(op, "isnotgreater")) return boolBin(cmp.d128_isNotGreater_ctx, case, ctx);
    if (eq(op, "isnotless")) return boolBin(cmp.d128_isNotLess_ctx, case, ctx);
    if (eq(op, "isordered")) return boolBin(cmp.d128_isOrdered_ctx, case, ctx);
    if (eq(op, "isunordered")) return boolBin(cmp.d128_isUnordered_ctx, case, ctx);
    if (eq(op, "sig_greater")) return boolBin(cmp.d128_isGreaterSignaling_ctx, case, ctx);
    if (eq(op, "sig_greater_equal")) return boolBin(cmp.d128_isGreaterEqualSignaling_ctx, case, ctx);
    if (eq(op, "sig_greater_unordered")) return boolBin(cmp.d128_isGreaterUnorderedSignaling_ctx, case, ctx);
    if (eq(op, "sig_less")) return boolBin(cmp.d128_isLessSignaling_ctx, case, ctx);
    if (eq(op, "sig_less_equal")) return boolBin(cmp.d128_isLessEqualSignaling_ctx, case, ctx);
    if (eq(op, "sig_less_unordered")) return boolBin(cmp.d128_isLessUnorderedSignaling_ctx, case, ctx);
    if (eq(op, "sig_not_greater")) return boolBin(cmp.d128_isNotGreaterSignaling_ctx, case, ctx);
    if (eq(op, "sig_not_less")) return boolBin(cmp.d128_isNotLessSignaling_ctx, case, ctx);

    if (eq(op, "totalorder")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        const y = decodeOperand(case.operands[1], src, ctx);
        return .{ .observed = .{ .Bool = tord.d128_isTotallyOrdered(x, y) }, .expected = .{ .Bool = eqStr(case.result, "1") }, .value_only = false };
    }
    if (eq(op, "totalordermag")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        const y = decodeOperand(case.operands[1], src, ctx);
        return .{ .observed = .{ .Bool = tord.d128_isTotallyOrderedMag(x, y) }, .expected = .{ .Bool = eqStr(case.result, "1") }, .value_only = false };
    }

    if (eq(op, "quantexp")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        return .{ .observed = .{ .Int = lsm.d128_quantumInt_ctxnull(x, ctx) }, .expected = .{ .Int = intExpected(case) }, .value_only = false };
    }
    if (eq(op, "ieeeclass")) {
        // Intel spells the class as its 0..9 code; dectest as a name.
        const x = decodeOperand(case.operands[0], src, ctx);
        const cls = d.d128_ieeeClass(x);
        if (src == .Dectest) {
            return .{ .observed = .{ .Str = dectestClassName(cls) }, .expected = .{ .Str = case.result }, .value_only = false };
        }
        return .{ .observed = .{ .Int = cls }, .expected = .{ .Int = intExpected(case) }, .value_only = false };
    }
    if (eq(op, "to_int64_rnint")) return intConv(toint.d128_toInt64TiesToEven_ctxnull, case, ctx);
    if (eq(op, "to_int64_rninta")) return intConv(toint.d128_toInt64TiesToAway_ctxnull, case, ctx);
    if (eq(op, "to_int64_ceil")) return intConv(toint.d128_toInt64TowardPositive_ctxnull, case, ctx);
    if (eq(op, "to_int64_floor")) return intConv(toint.d128_toInt64TowardNegative_ctxnull, case, ctx);
    if (eq(op, "to_int64_int")) return intConv(toint.d128_toInt64TowardZero_ctxnull, case, ctx);
    if (eq(op, "to_int64_xrnint")) return intConv(toint.d128_toInt64TiesToEvenSignalInexact_ctxnull, case, ctx);
    if (eq(op, "to_int64_xrninta")) return intConv(toint.d128_toInt64TiesToAwaySignalInexact_ctxnull, case, ctx);
    if (eq(op, "to_int64_xceil")) return intConv(toint.d128_toInt64TowardPositiveSignalInexact_ctxnull, case, ctx);
    if (eq(op, "to_int64_xfloor")) return intConv(toint.d128_toInt64TowardNegativeSignalInexact_ctxnull, case, ctx);
    if (eq(op, "to_int64_xint")) return intConv(toint.d128_toInt64TowardZeroSignalInexact_ctxnull, case, ctx);

    // decimal → unsigned int64, full directed family (five directions ×
    // {quiet, signal-inexact}). Expected can exceed i64 max (e.g. Intel's 2^63
    // invalid sentinel), so the u64 result is parsed/carried as a bit pattern.
    if (eq(op, "to_uint64_rnint")) return uintConv(toint.d128_toUInt64TiesToEven_ctxnull, case, ctx);
    if (eq(op, "to_uint64_rninta")) return uintConv(toint.d128_toUInt64TiesToAway_ctxnull, case, ctx);
    if (eq(op, "to_uint64_ceil")) return uintConv(toint.d128_toUInt64TowardPositive_ctxnull, case, ctx);
    if (eq(op, "to_uint64_floor")) return uintConv(toint.d128_toUInt64TowardNegative_ctxnull, case, ctx);
    if (eq(op, "to_uint64_int")) return uintConv(toint.d128_toUInt64TowardZero_ctxnull, case, ctx);
    if (eq(op, "to_uint64_xrnint")) return uintConv(toint.d128_toUInt64TiesToEvenSignalInexact_ctxnull, case, ctx);
    if (eq(op, "to_uint64_xrninta")) return uintConv(toint.d128_toUInt64TiesToAwaySignalInexact_ctxnull, case, ctx);
    if (eq(op, "to_uint64_xceil")) return uintConv(toint.d128_toUInt64TowardPositiveSignalInexact_ctxnull, case, ctx);
    if (eq(op, "to_uint64_xfloor")) return uintConv(toint.d128_toUInt64TowardNegativeSignalInexact_ctxnull, case, ctx);
    if (eq(op, "to_uint64_xint")) return uintConv(toint.d128_toUInt64TowardZeroSignalInexact_ctxnull, case, ctx);

    if (eq(op, "samequantum")) {
        const x = decodeOperand(case.operands[0], src, ctx);
        const y = decodeOperand(case.operands[1], src, ctx);
        return .{ .observed = .{ .Bool = lsm.d128_isSameQuantum(x, y) }, .expected = .{ .Bool = eqStr(case.result, "1") }, .value_only = true };
    }

    if (eq(op, "pow")) return binDec(powm.d128_pow_ctx, case, ctx, true); // Intel bid128_pow too: first-NaN-wins rewrite
    if (eq(op, "pown")) return decIntArg(pownm.d128_pown_ctx, case, ctx);
    if (eq(op, "rootn")) return decIntArg(rootnm.d128_rootn_ctx, case, ctx);
    if (eq(op, "compound")) return decIntArg(compoundm.d128_compound_ctx, case, ctx);
    if (eq(op, "hypot")) return binDec(hypotm.d128_hypot_ctx, case, ctx, true); // first-NaN-wins rewrite for Intel, as C's decBinary
    if (eq(op, "powr")) return binDec(powrm.d128_powr_ctx, case, ctx, true);

    // Intel-only conversions (RosettaCoveragePartitionWorkOrder.md Phase 1).
    if (eq(op, "from_int64")) {
        const n = std.fmt.parseInt(i64, case.operands[0], 10) catch 0;
        return .{ .observed = .{ .Dec = d.d128_fromInt64(n) }, .expected = decOp(case), .value_only = false };
    }
    if (eq(op, "from_uint64")) {
        const n = std.fmt.parseInt(u64, case.operands[0], 10) catch 0;
        return .{ .observed = .{ .Dec = d.d128_fromUInt64(n) }, .expected = decOp(case), .value_only = false };
    }
    // Rounding parse: rounds to 34 digits in the case's mode, raises flags. A
    // rejected string yields NaN (+ invalid).
    if (eq(op, "parse_ctx")) {
        return .{ .observed = .{ .Dec = parseOrNaNctx(case.operands[0], ctx) }, .expected = decOp(case), .value_only = false };
    }
    // Quiet round-to-integral in the case's rounding direction.
    if (eq(op, "round_integral_mode")) {
        const r = case.rounding;
        if (r.code == Round.ROUND_TOWARD_NEGATIVE.code) return unaryDecCtx(toint.d128_roundToIntegralTowardNegative_ctx, case, ctx, decOp(case), false);
        if (r.code == Round.ROUND_TOWARD_POSITIVE.code) return unaryDecCtx(toint.d128_roundToIntegralTowardPositive_ctx, case, ctx, decOp(case), false);
        if (r.code == Round.ROUND_TOWARD_ZERO.code) return unaryDecCtx(toint.d128_roundToIntegralTowardZero_ctx, case, ctx, decOp(case), false);
        if (r.code == Round.ROUND_TIES_TO_AWAY.code) return unaryDecCtx(toint.d128_roundToIntegralTiesToAway_ctx, case, ctx, decOp(case), false);
        if (r.code == Round.ROUND_TIES_TO_EVEN.code) return unaryDecCtx(toint.d128_roundToIntegralTiesToEven_ctx, case, ctx, decOp(case), false);
        return unaryDecCtx(toint.d128_roundToIntegralSignalInexact, case, ctx, decOp(case), false);
    }
    // Convert to Int64, signaling inexact, in the case's rounding direction.
    if (eq(op, "to_int64_xmode")) {
        const r = case.rounding;
        if (r.code == Round.ROUND_TOWARD_NEGATIVE.code) return intConv(toint.d128_toInt64TowardNegativeSignalInexact_ctxnull, case, ctx);
        if (r.code == Round.ROUND_TOWARD_POSITIVE.code) return intConv(toint.d128_toInt64TowardPositiveSignalInexact_ctxnull, case, ctx);
        if (r.code == Round.ROUND_TOWARD_ZERO.code) return intConv(toint.d128_toInt64TowardZeroSignalInexact_ctxnull, case, ctx);
        if (r.code == Round.ROUND_TIES_TO_AWAY.code) return intConv(toint.d128_toInt64TiesToAwaySignalInexact_ctxnull, case, ctx);
        if (r.code == Round.ROUND_TIES_TO_EVEN.code) return intConv(toint.d128_toInt64TiesToEvenSignalInexact_ctxnull, case, ctx);
        // The GDAS modes have no named per-mode entry.
        const x = decodeOperand(case.operands[0], case.source, ctx);
        const v = toint.d128_toInt64SignalInexact_rnd_ctxnull(x, r, ctx);
        return .{ .observed = .{ .Int = v }, .expected = .{ .Int = intExpected(case) }, .value_only = false };
    }

    return null;
}

/// dectest's class names, indexed by the IEEE class code (Intel's bid128_class
/// numbering: 0 sNaN ... 9 +Infinity).
pub fn dectestClassName(cls: i64) []const u8 {
    return switch (cls) {
        0 => "sNaN",
        1 => "NaN",
        2 => "-Infinity",
        3 => "-Normal",
        4 => "-Subnormal",
        5 => "-Zero",
        6 => "+Zero",
        7 => "+Subnormal",
        8 => "+Normal",
        9 => "+Infinity",
        else => "?class",
    };
}

/// Operand count every case of a dispatch token must carry (Rosetta.md §9,
/// R-7), or null for a token with no dispatch arm. An explicit table so it
/// ports verbatim.
pub fn arity(op: []const u8) ?usize {
    const two = [_][]const u8{
        "add",                "subtract",              "multiply",        "divide",
        "copysign",           "compare",               "comparesig",      "comparetotal",
        "comparetotmag",      "quantize",              "divideint",       "remainder",
        "remaindernear",      "scaleb",                "samequantum",     "max",
        "min",                "maxmag",                "minmag",          "minimum",
        "maximum",            "minimummag",            "maximummag",      "isequal",
        "isnotequal",         "isgreater",             "isgreaterequal",  "isgreaterunordered",
        "isless",             "islessequal",           "islessunordered", "isnotgreater",
        "isnotless",          "isordered",             "isunordered",     "sig_greater",
        "sig_greater_equal",  "sig_greater_unordered", "sig_less",        "sig_less_equal",
        "sig_less_unordered", "sig_not_greater",       "sig_not_less",    "totalorder",
        "totalordermag",      "pow",                   "pown",            "rootn",
        "compound",           "hypot",                 "powr",
    };
    const one = [_][]const u8{
        "abs",                 "copyabs",                 "minus",                       "copynegate",
        "copy",                "reduce",                  "apply",                       "sqrt",
        "square",              "exp",                     "exp10",                       "log",
        "log10",               "logp1",                   "log2p1",                      "log10p1",
        "expm1",               "exp10m1",                 "tosci",                       "toeng",
        "toexp",               "toraw",                   "logb",                        "nextplus",
        "nextminus",           "tointegralx",             "round_integral_nearest_even", "round_integral_nearest_away",
        "round_integral_zero", "round_integral_positive", "round_integral_negative",     "isfinite",
        "isinf",               "isnan",                   "isqnan",                      "isnormal",
        "issignaling",         "issigned",                "issubnormal",                 "iszero",
        "quantexp",            "ieeeclass",               "to_int64_rnint",              "to_int64_rninta",
        "to_int64_ceil",       "to_int64_floor",          "to_int64_int",                "to_int64_xrnint",
        "to_int64_xrninta",    "to_int64_xceil",          "to_int64_xfloor",             "to_int64_xint",
        "to_uint64_rnint",     "to_uint64_rninta",        "to_uint64_ceil",              "to_uint64_floor",
        "to_uint64_int",       "to_uint64_xrnint",        "to_uint64_xrninta",           "to_uint64_xceil",
        "to_uint64_xfloor",    "to_uint64_xint",          "fitsint64",                   "fitsuint64",
        "from_bid64",          "from_dpd64",              "parse",                       "from_int64",
        "from_uint64",         "parse_ctx",               "round_integral_mode",         "to_int64_xmode",
        "exp2",                "exp2m1",                  "log2",                        "rSqrt",
        "tointellibbid",
    };
    if (std.mem.eql(u8, op, "fma") or std.mem.eql(u8, op, "fms")) return 3;
    for (two) |t| {
        if (std.mem.eql(u8, t, op)) return 2;
    }
    for (one) |t| {
        if (std.mem.eql(u8, t, op)) return 1;
    }
    return null;
}

/// R-7 operand-count rule. Too few operands is always an error. Intel's own
/// runner (readtest.c) splits a line by token count and passes each function
/// only the operands it takes, so an Intel line may carry extra operands the op
/// ignores (18 nextup/nextdown lines do). Every other source must match.
fn operandCountOK(case: *const Case) bool {
    const n = arity(case.operation) orelse return false;
    if (case.source == .Intel) return case.operands.len >= n;
    return case.operands.len == n;
}

// MARK: - Dispatch helpers

inline fn eq(a: []const u8, comptime b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
inline fn eqStr(a: []const u8, comptime b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn unaryDec(comptime f: anytype, case: *const Case, ctx: *Context, expected: Val, value_only: bool) Dispatched {
    const x = decodeOperand(case.operands[0], case.source, ctx);
    return .{ .observed = .{ .Dec = f(x) }, .expected = expected, .value_only = value_only };
}
fn unaryDecCtx(comptime f: anytype, case: *const Case, ctx: *Context, expected: Val, value_only: bool) Dispatched {
    const x = decodeOperand(case.operands[0], case.source, ctx);
    return .{ .observed = .{ .Dec = f(x, ctx) }, .expected = expected, .value_only = value_only };
}
fn binDec(comptime f: anytype, case: *const Case, ctx: *Context, intel_rewrite: bool) Dispatched {
    const x = decodeOperand(case.operands[0], case.source, ctx);
    const y = decodeOperand(case.operands[1], case.source, ctx);
    var exp = decodeExpectedDec(case.result, case.source);
    if (intel_rewrite and case.source == .Intel) exp = intelNanBinary(x, y, exp);
    return .{ .observed = .{ .Dec = f(x, y, ctx) }, .expected = .{ .Dec = exp }, .value_only = false };
}
fn binDecCtxPlain(comptime f: anytype, case: *const Case, ctx: *Context) Dispatched {
    const x = decodeOperand(case.operands[0], case.source, ctx);
    const y = decodeOperand(case.operands[1], case.source, ctx);
    return .{ .observed = .{ .Dec = f(x, y, ctx) }, .expected = .{ .Dec = decodeExpectedDec(case.result, case.source) }, .value_only = false };
}
fn numberOp(comptime f: anytype, case: *const Case, ctx: *Context, is_max: bool) Dispatched {
    const x = decodeOperand(case.operands[0], case.source, ctx);
    const y = decodeOperand(case.operands[1], case.source, ctx);
    var exp = decodeExpectedDec(case.result, case.source);
    if (case.source == .Intel) {
        exp = intelNanBinary(x, y, exp);
        exp = intelNumber(x, y, exp, is_max);
    }
    return .{ .observed = .{ .Dec = f(x, y, ctx) }, .expected = .{ .Dec = exp }, .value_only = false };
}
fn strFmt(style: i64, case: *const Case, ctx: *Context) Dispatched {
    const x = decodeOperand(case.operands[0], case.source, ctx);
    var buf: [64]u8 = undefined;
    const n = printm.d128_format(x, style, &buf);
    // The observed string must outlive this call; dup into the failures arena
    // only on mismatch — here just compare directly by copying into a fixed slot.
    return .{ .observed = .{ .Str = dupGlobal(buf[0..@intCast(n)]) }, .expected = .{ .Str = case.result }, .value_only = false };
}
fn boolUnary(comptime f: anytype, case: *const Case, ctx: *Context) Dispatched {
    const x = decodeOperand(case.operands[0], case.source, ctx);
    return .{ .observed = .{ .Bool = f(x) }, .expected = .{ .Bool = eqStr(case.result, "1") }, .value_only = false };
}
fn boolBin(comptime f: anytype, case: *const Case, ctx: *Context) Dispatched {
    const x = decodeOperand(case.operands[0], case.source, ctx);
    const y = decodeOperand(case.operands[1], case.source, ctx);
    return .{ .observed = .{ .Bool = f(x, y, ctx) }, .expected = .{ .Bool = eqStr(case.result, "1") }, .value_only = false };
}
fn intBin(comptime f: anytype, case: *const Case, ctx: *Context, value_only: bool) Dispatched {
    const x = decodeOperand(case.operands[0], case.source, ctx);
    const y = decodeOperand(case.operands[1], case.source, ctx);
    return .{ .observed = .{ .Int = f(x, y) }, .expected = .{ .Int = intExpected(case) }, .value_only = value_only };
}
fn intConv(comptime f: anytype, case: *const Case, ctx: *Context) Dispatched {
    const x = decodeOperand(case.operands[0], case.source, ctx);
    return .{ .observed = .{ .Int = f(x, ctx) }, .expected = .{ .Int = intExpected(case) }, .value_only = false };
}
// Unsigned convert-to-integer arm. The expected string can exceed i64 max, so it
// is parsed with an unsigned parse and both sides carry the u64 bit pattern in
// the .Int payload; equality is bit-exact (see the invalid allowance in
// valueMatches: our core returns 0 where Intel uses 2^63 on an invalid input).
fn uintExpected(case: *const Case) i64 {
    const v = std.fmt.parseInt(u64, case.result, 10) catch return INT64_MIN;
    return @bitCast(v);
}
fn uintConv(comptime f: anytype, case: *const Case, ctx: *Context) Dispatched {
    const x = decodeOperand(case.operands[0], case.source, ctx);
    return .{ .observed = .{ .Int = @bitCast(f(x, ctx)) }, .expected = .{ .Int = uintExpected(case) }, .value_only = false };
}
fn decIntArg(comptime f: anytype, case: *const Case, ctx: *Context) Dispatched {
    const x = decodeOperand(case.operands[0], case.source, ctx);
    const n = parseIntArg(case.operands[1]);
    return .{ .observed = .{ .Dec = f(x, n, ctx) }, .expected = .{ .Dec = decodeExpectedDec(case.result, case.source) }, .value_only = false };
}

// A tiny global bump buffer for the transient formatted-string observed values
// (compared immediately in reconcile; never needs to persist across cases).
var strScratch: [128]u8 = undefined;
fn dupGlobal(s: []const u8) []const u8 {
    @memcpy(strScratch[0..s.len], s);
    return strScratch[0..s.len];
}

// MARK: - Reconcile

fn valueMatches(observed: Val, expected: Val, invalid: bool) bool {
    if (invalid and observed == .Int and expected == .Int) {
        const sentinel = struct {
            fn f(v: i64) bool {
                // Invalid convert-to-integer returns an implementation-defined
                // sentinel: signed ops use Int32.min (Intel) or Int64.min (this
                // library); unsigned toUInt64 uses 0 (this library) or 2^63 =
                // Int64.min bit-pattern (Intel). Accept any of those pairings.
                return (v == INT64_MIN) or (v == INT32_MIN) or (v == 0);
            }
        }.f;
        if (sentinel(observed.Int) and sentinel(expected.Int)) return true;
    }
    return observed.equals(expected);
}

const Reconciled = struct { pass: bool, detail: []const u8 };

fn reconcilePlain(a: std.mem.Allocator, case: *const Case, observed: Val, expected: Val, value_only: bool, observed_flags: []const u8) Reconciled {
    const invalid = std.mem.indexOfScalar(u8, observed_flags, 'i') != null;
    const value_ok = valueMatches(observed, expected, invalid);
    const check_flags = !(case.source == .Dectest and value_only);
    const flags_ok = !check_flags or std.mem.eql(u8, observed_flags, case.expected_flags);
    if (value_ok and flags_ok) return .{ .pass = true, .detail = "" };
    return .{ .pass = false, .detail = std.fmt.allocPrint(a, "value obs: {s} exp: {s} ok={} | flags obs: '{s}' exp: '{s}' ok={} checked={}", .{ valStr(a, observed), valStr(a, expected), value_ok, observed_flags, case.expected_flags, flags_ok, check_flags }) catch "?" };
}

const TRAP_WRAP_BIAS: i64 = 9216;

/// The fptest trap un-wrap for the public-API (wrapper) runner
/// (WrapperSkipParityWorkOrder.md WS-2): the same delta and `scaleB` as the core
/// path below, with values crossing as public BID128 patterns. Returns the
/// un-wrapped expected value, or null if the line is not a trapped
/// overflow/underflow (then the value compares as written). On non-null the
/// caller asserts the value only — trapped flags follow 1985 conventions.
/// The addend that makes fma compute the cairo `*-` (a*b - c): -c, except that a
/// NaN c propagates unchanged (CairoVectorsWorkOrder.md D-1 (a); 754-2019 §6.3
/// leaves a NaN result's sign unspecified, and the corpus expects the operand's).
fn fmsAddend(c: D128) D128 {
    return if (d.d128_isNaN(c)) c else nc.d128_negate(c);
}

/// Cairo has no trap column and no `#` result (CairoVectorsWorkOrder.md C-3). A
/// case that shows either is a failure, never an fptest-style un-wrap or
/// any-value pass. null = clean. Past this guard a cairo case reconciles on the
/// plain path: bitwise value, flags exact including `u` (C-6, D-2 (a)).
pub fn cairoQuirk(case: *const Case) ?[]const u8 {
    if (case.traps.len != 0) return "cairo: unexpected trap column";
    if (eq(case.result, "#")) return "cairo: unexpected '#' result";
    return null;
}

/// A cairo expected result as its BID128 pattern, so the public-API (wrapper)
/// runner compares bitwise against the core runner's decode (C-6).
pub fn cairoExpectedBid128(s: []const u8) u128 {
    return bidm.d128_to_bid128(decodeFptest(s)).v;
}

pub fn trapUnwrapPublic(case: *const Case, observed: u128, expected: u128, overflowed: bool) ?u128 {
    const delta = trapWrapDelta(case, bidm.d128_from_bid128(.{ .v = observed }), overflowed) orelse return null;
    var fl = Flags.new();
    var uctx = Context.make(case.rounding, &fl);
    const unwrapped = lsm.d128_scaleB_ctxnull(bidm.d128_from_bid128(.{ .v = expected }), delta, &uctx);
    return bidm.d128_to_bid128(unwrapped).v;
}

fn trapWrapDelta(case: *const Case, observed: D128, overflowed: bool) ?i64 {
    const has = struct {
        fn f(s: []const u8, c: u8) bool {
            return std.mem.indexOfScalar(u8, s, c) != null;
        }
    }.f;
    if (has(case.traps, 'o') and has(case.expected_flags, 'o') and overflowed) return TRAP_WRAP_BIAS;
    if (has(case.traps, 'u') and has(case.expected_flags, 'u') and d.d128_isFinite(observed) and !d.d128_isNormal(observed)) return -TRAP_WRAP_BIAS;
    return null;
}

fn reconcileFptest(a: std.mem.Allocator, case: *const Case, observed: Val, expected: Val, observed_flags: []const u8, ctx: *Context) Reconciled {
    if (observed != .Dec or expected != .Dec) return .{ .pass = false, .detail = "fptest non-dec result" };
    const obs = observed.Dec;
    const exp = expected.Dec;

    if (!std.mem.eql(u8, case.result, "#") and !d.d128_bitwiseEQ(obs, exp)) {
        if (trapWrapDelta(case, obs, ctx.isOverflow())) |delta| {
            var fl = Flags.new();
            var uctx = Context.make(case.rounding, &fl);
            _ = &uctx;
            const unwrapped = lsm.d128_scaleB_ctxnull(exp, delta, &uctx);
            if (d.d128_bitwiseEQ(unwrapped, obs)) return .{ .pass = true, .detail = "" };
            return .{ .pass = false, .detail = a.dupe(u8, "trap-unwrap mismatch") catch "?" };
        }
        return .{ .pass = false, .detail = std.fmt.allocPrint(a, "value obs: {s} exp: {s}", .{ fmtDec(a, obs), fmtDec(a, exp) }) catch "?" };
    }

    // Flags, tininess `u` stripped from both sides.
    if (std.mem.indexOfScalar(u8, observed_flags, 'u') != null and std.mem.indexOfScalar(u8, case.expected_flags, 'u') == null) {
        return .{ .pass = false, .detail = a.dupe(u8, "reported underflow but fptest did not") catch "?" };
    }
    const exp_sin_u = filterOut(a, case.expected_flags, 'u');
    const obs_sin_u = filterOut(a, observed_flags, 'u');
    if (!std.mem.eql(u8, exp_sin_u, obs_sin_u)) {
        return .{ .pass = false, .detail = std.fmt.allocPrint(a, "flags obs: '{s}' exp: '{s}' (u-stripped)", .{ observed_flags, case.expected_flags }) catch "?" };
    }
    return .{ .pass = true, .detail = "" };
}

fn filterOut(a: std.mem.Allocator, s: []const u8, drop: u8) []const u8 {
    var buf = a.alloc(u8, s.len) catch @panic("oom");
    var n: usize = 0;
    for (s) |c| {
        if (c != drop) {
            buf[n] = c;
            n += 1;
        }
    }
    return buf[0..n];
}

// MARK: - Run loop

pub const Outcome = struct {
    passed: u64 = 0,
    failed: u64 = 0,
    skipped: u64 = 0,
    failures: std.ArrayList([]const u8) = .empty,
    /// Skipped cases by reason tag (the <source>.skip tag).
    reasons: std.StringArrayHashMapUnmanaged(u64) = .empty,
};

const FAILURE_CAP: usize = 40;

pub fn runCase(a: std.mem.Allocator, case: *const Case, out: *Outcome) void {
    // Per-line vector filters, from resources/rosetta/<source>.skip.
    if (shared.skipTag(case)) |tag| {
        out.skipped += 1;
        const gop = out.reasons.getOrPut(a, tag) catch @panic("oom");
        if (!gop.found_existing) gop.value_ptr.* = 0;
        gop.value_ptr.* += 1;
        return;
    }

    // R-7: a line whose operand count doesn't fit its op is a failure naming it,
    // never a crash or a silent drop. Skip-list it (with a reason) to accept it.
    if (!operandCountOK(case)) {
        out.failed += 1;
        if (out.failures.items.len < FAILURE_CAP) {
            out.failures.append(a, std.fmt.allocPrint(a, "[{s}] {s}\n  operand count {d} does not fit op '{s}' (arity {?d})", .{ @tagName(case.source), case.text, case.operands.len, case.operation, arity(case.operation) }) catch "?") catch {};
        }
        return;
    }

    var fl = Flags.new();
    var ctx = Context.make(case.rounding, &fl);
    const disp = dispatch(case, &ctx) orelse {
        // An included op with no dispatch arm is a failure, not a gap (R-7).
        out.failed += 1;
        if (out.failures.items.len < FAILURE_CAP) {
            out.failures.append(a, std.fmt.allocPrint(a, "[{s}] {s}\n  no dispatch arm for '{s}'", .{ @tagName(case.source), case.text, case.operation }) catch "?") catch {};
        }
        return;
    };

    var flagBuf: [8]u8 = undefined;
    const nf = ctx.exceptionLetters(&flagBuf);
    const observed_flags = flagBuf[0..nf];

    const rec = switch (case.source) {
        .Dectest, .Intel, .Native => reconcilePlain(a, case, disp.observed, disp.expected, disp.value_only, observed_flags),
        .Fptest => reconcileFptest(a, case, disp.observed, disp.expected, observed_flags, &ctx),
        .Cairo => if (cairoQuirk(case)) |q| Reconciled{ .pass = false, .detail = q } else reconcilePlain(a, case, disp.observed, disp.expected, disp.value_only, observed_flags),
    };

    if (rec.pass) {
        out.passed += 1;
    } else {
        out.failed += 1;
        if (out.failures.items.len < FAILURE_CAP) {
            out.failures.append(a, std.fmt.allocPrint(a, "[{s}] {s}\n  {s}", .{ @tagName(case.source), case.text, rec.detail }) catch "?") catch {};
        }
    }
}

const shared = @import("shared.zig");
const report = @import("report.zig");

/// One runner (`core`) over one source: every file the shared data selects,
/// reported and checked (report.zig). Native has no source total (R-4).
pub fn runSource(source: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    const io = threaded.io();

    var rep = report.Report.init(a, "core", source);
    const is_native = std.mem.eql(u8, source, "native");
    const files = if (is_native) native_corpus.selection(a, io, shared.CORPUS_DIR, "core").run.items else shared.files(source);
    for (files) |file| {
        var out = Outcome{};
        if (std.mem.eql(u8, source, "cairo")) {
            runCairoFile(a, io, file, &out);
        } else {
            for (report.cases(a, io, "core", source, file)) |*case| runCase(a, case, &out);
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
    var rd = report.CairoReader.init(a, io, "core", file);
    var batch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer batch.deinit();
    while (rd.next(batch.allocator())) |batch_cases| {
        const ba = batch.allocator();
        var bo = Outcome{};
        for (batch_cases) |*case| runCase(ba, case, &bo);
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
    var rep = report.Report.init(a, "core", "native");
    rep.checkRows(native_corpus.selection(a, threaded.io(), shared.CORPUS_DIR, "core").run.items);
    try rep.checkRowsOnly();
}
