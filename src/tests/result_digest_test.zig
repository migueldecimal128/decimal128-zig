// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT
// Result digests (PortParityCheckWorkOrder.md, check C1). Every core computes
// the digests in resources/rosetta/digests.tsv from the same generated inputs:
// a hash of the BID128 result and the exception flags of every call. A
// difference in any result, in any port, changes the digest. The generator,
// operands and hash are specified in resources/rosetta/digests.md.
//
// Lines whose digest is "-" are computed and printed, for recording. Set
// PARITY_DIGEST_RECORD=1 to print every line instead of checking it.

const std = @import("std");
const D128 = @import("../core/d128.zig").D128;
const Round = @import("../core/round.zig").Round;
const Context = @import("../core/context.zig").Context;
const Flags = @import("../core/flags.zig").Flags;
const d128_parse = @import("../core/d128_parse.zig").d128_parse;
const d128_to_bid128 = @import("../core/d128_codec_bid.zig").d128_to_bid128;
const addm = @import("../core/d128_arith_add.zig");
const subm = @import("../core/d128_arith_sub.zig");
const mulm = @import("../core/d128_arith_mul.zig");
const divm = @import("../core/d128_arith_div.zig");
const fmam = @import("../core/d128_arith_fma.zig");
const sqrtm = @import("../core/d128_sqrt.zig");
const quantm = @import("../core/d128_logb_scaleb.zig");
const powm = @import("../core/d128_pow.zig");
const powrm = @import("../core/d128_powr.zig");
const hypotm = @import("../core/d128_hypot.zig");
const rsqrtm = @import("../core/d128_rsqrt.zig");
const expm = @import("../core/d128_exp.zig");
const logm = @import("../core/d128_log.zig");
const lp1m = @import("../core/d128_logp1_expm1.zig");
const compoundm = @import("../core/d128_compound.zig");
const pownm = @import("../core/d128_pown.zig");
const rootnm = @import("../core/d128_rootn.zig");
const hyperbolicm = @import("../core/d128_hyperbolic.zig");
const trigm = @import("../core/d128_trig.zig");
const trigpim = @import("../core/d128_trig_pi.zig");
const inversetrigm = @import("../core/d128_inverse_trig.zig");

const DIGESTS_PATH = "resources/rosetta/digests.tsv";
const MAX_FILE = 1 << 20;

/// SplitMix64, as in digests.md.
const DigestRng = struct {
    state: u64,
};

/// The SplitMix64 output function.
fn digestMix(zIn: u64) u64 {
    var z = zIn;
    z = (z ^ (z >> 30)) *% 0xBF58_476D_1CE4_E5B9;
    z = (z ^ (z >> 27)) *% 0x94D0_49BB_1331_11EB;
    return z ^ (z >> 31);
}

fn digestNext(rng: *DigestRng) u64 {
    rng.state +%= 0x9E37_79B9_7F4A_7C15;
    return digestMix(rng.state);
}

/// A decimal operand string (digests.md, "Operands") written into buf.
fn digestDecimalString(rng: *DigestRng, buf: *[64]u8) []const u8 {
    const c = digestNext(rng) % 16;
    if (c == 0) {
        const k = digestNext(rng) % 6;
        if (k == 0) {
            return "NaN";
        }
        if (k == 1) {
            return "-NaN";
        }
        if (k == 2) {
            return "sNaN";
        }
        if (k == 3) {
            return "Inf";
        }
        if (k == 4) {
            return "-Inf";
        }
        const s = digestNext(rng) % 2;
        const e: i64 = @as(i64, @intCast(digestNext(rng) % 41)) - 20;
        return std.fmt.bufPrint(buf, "{s}0E{d}", .{ if (s == 1) "-" else "", e }) catch @panic("digest buffer");
    }
    const s = digestNext(rng) % 2;
    const n: i64 = 1 + @as(i64, @intCast(digestNext(rng) % 34));
    var pos: usize = 0;
    if (s == 1) {
        buf[pos] = '-';
        pos += 1;
    }
    var i: i64 = 0;
    while (i < n) {
        buf[pos] = '0' + @as(u8, @intCast(digestNext(rng) % 10));
        pos += 1;
        i += 1;
    }
    var q: i64 = 0;
    if (c <= 2) {
        q = @as(i64, @intCast(digestNext(rng) % 12288)) - 6176;
    } else {
        const e: i64 = @as(i64, @intCast(digestNext(rng) % 41)) - 20;
        q = e - (n - 1);
    }
    const tail = std.fmt.bufPrint(buf[pos..], "E{d}", .{q}) catch @panic("digest buffer");
    return buf[0 .. pos + tail.len];
}

fn digestDecimal(rng: *DigestRng) D128 {
    var buf: [64]u8 = undefined;
    const text = digestDecimalString(rng, &buf);
    var x: D128 = undefined;
    if (!d128_parse(&x, text)) {
        std.debug.panic("digest operand did not parse: {s}", .{text});
    }
    return x;
}

/// An integer operand in [-1000, 1000].
fn digestInteger(rng: *DigestRng) i64 {
    return @as(i64, @intCast(digestNext(rng) % 2001)) - 1000;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// One call of op, drawing its operands in argument order.
fn digestCall(op: []const u8, rng: *DigestRng, mode: Round, ctx: *Context) D128 {
    if (eql(op, "sqrt")) {
        return sqrtm.d128_sqrt_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "exp")) {
        return expm.d128_exp_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "exp10")) {
        return expm.d128_exp10_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "expm1")) {
        return lp1m.d128_expm1_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "exp10m1")) {
        return lp1m.d128_exp10m1_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "exp2")) {
        return expm.d128_exp2_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "exp2m1")) {
        return lp1m.d128_exp2m1_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "log2")) {
        return logm.d128_log2_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "rSqrt")) {
        return rsqrtm.d128_rSqrt_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "sinh")) {
        return hyperbolicm.d128_sinh_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "cosh")) {
        return hyperbolicm.d128_cosh_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "tanh")) {
        return hyperbolicm.d128_tanh_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "asinh")) {
        return hyperbolicm.d128_asinh_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "acosh")) {
        return hyperbolicm.d128_acosh_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "atanh")) {
        return hyperbolicm.d128_atanh_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "sin")) {
        return trigm.d128_sin_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "cos")) {
        return trigm.d128_cos_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "tan")) {
        return trigm.d128_tan_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "asin")) {
        return inversetrigm.d128_asin_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "acos")) {
        return inversetrigm.d128_acos_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "atan")) {
        return inversetrigm.d128_atan_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "sinPi")) {
        return trigpim.d128_sinPi_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "cosPi")) {
        return trigpim.d128_cosPi_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "tanPi")) {
        return trigpim.d128_tanPi_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "asinPi")) {
        return inversetrigm.d128_asinPi_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "acosPi")) {
        return inversetrigm.d128_acosPi_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "atanPi")) {
        return inversetrigm.d128_atanPi_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "log")) {
        return logm.d128_log_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "logp1")) {
        return lp1m.d128_logp1_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "log10")) {
        return logm.d128_log10_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "log10p1")) {
        return lp1m.d128_log10p1_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "log2p1")) {
        return lp1m.d128_log2p1_rnd_ctxnull(digestDecimal(rng), mode, ctx);
    }
    if (eql(op, "compound") or eql(op, "pown") or eql(op, "rootn")) {
        const x = digestDecimal(rng);
        const n = digestInteger(rng);
        if (eql(op, "compound")) {
            return compoundm.d128_compound_rnd_ctxnull(x, n, mode, ctx);
        }
        if (eql(op, "pown")) {
            return pownm.d128_pown_rnd_ctxnull(x, n, mode, ctx);
        }
        return rootnm.d128_rootn_rnd_ctxnull(x, n, mode, ctx);
    }
    const x = digestDecimal(rng);
    const y = digestDecimal(rng);
    if (eql(op, "add")) {
        return addm.d128_add_rnd_ctxnull(x, y, mode, ctx);
    }
    if (eql(op, "subtract")) {
        return subm.d128_subtract_rnd_ctxnull(x, y, mode, ctx);
    }
    if (eql(op, "multiply")) {
        return mulm.d128_multiply_rnd_ctxnull(x, y, mode, ctx);
    }
    if (eql(op, "divide")) {
        return divm.d128_divide_rnd_ctxnull(x, y, mode, ctx);
    }
    if (eql(op, "pow")) {
        return powm.d128_pow_rnd_ctxnull(x, y, mode, ctx);
    }
    if (eql(op, "powr")) {
        return powrm.d128_powr_rnd_ctxnull(x, y, mode, ctx);
    }
    if (eql(op, "hypot")) {
        return hypotm.d128_hypot_rnd_ctxnull(x, y, mode, ctx);
    }
    if (eql(op, "quantize")) {
        return quantm.d128_quantize_rnd_ctxnull(x, y, mode, ctx);
    }
    // The first operand drawn is the first argument: atan2(y, x) is called with (x, y) here.
    if (eql(op, "atan2")) {
        return inversetrigm.d128_atan2_rnd_ctxnull(x, y, mode, ctx);
    }
    if (eql(op, "atan2Pi")) {
        return inversetrigm.d128_atan2Pi_rnd_ctxnull(x, y, mode, ctx);
    }
    if (eql(op, "fma")) {
        const z = digestDecimal(rng);
        return fmam.d128_fma_rnd_ctxnull(x, y, z, mode, ctx);
    }
    std.debug.panic("digests.tsv: unknown op {s}", .{op});
}

const DIGEST_MODES = [_]Round{
    Round.ROUND_TIES_TO_EVEN,
    Round.ROUND_TIES_TO_AWAY,
    Round.ROUND_TOWARD_ZERO,
    Round.ROUND_TOWARD_POSITIVE,
    Round.ROUND_TOWARD_NEGATIVE,
};

/// The digest of one table line (digests.md, "Digest").
fn digestLine(op: []const u8, mode: usize, count: i64, seed: u64) u64 {
    var rng = DigestRng{ .state = seed };
    var h: u64 = 0;
    var i: i64 = 0;
    while (i < count) {
        var flags = Flags.new();
        var ctx = Context.make(DIGEST_MODES[mode], &flags);
        const r = d128_to_bid128(digestCall(op, &rng, DIGEST_MODES[mode], &ctx));
        const lo: u64 = @bitCast(r.dw0());
        const hi: u64 = @bitCast(r.dw1());
        const f: u64 = @bitCast(flags.raw());
        h = digestMix(h ^ lo);
        h = digestMix(h ^ hi);
        h = digestMix(h ^ f);
        i += 1;
    }
    return h;
}

test "resultDigests" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    const io = threaded.io();

    const recEnv: ?[]const u8 = std.testing.environ.getAlloc(a, "PARITY_DIGEST_RECORD") catch |e| switch (e) {
        error.EnvironmentVariableMissing => null,
        else => std.debug.panic("PARITY_DIGEST_RECORD: {s}", .{@errorName(e)}),
    };
    const record = (recEnv != null) and eql(recEnv.?, "1");
    const text = std.Io.Dir.cwd().readFileAlloc(io, DIGESTS_PATH, a, .limited(MAX_FILE)) catch |e|
        std.debug.panic("cannot read {s}: {s}", .{ DIGESTS_PATH, @errorName(e) });
    var failures: usize = 0;
    var checked: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if ((line.len == 0) or (line[0] == '#')) {
            continue;
        }
        var fields: [5][]const u8 = undefined;
        var nf: usize = 0;
        var it = std.mem.splitScalar(u8, line, '\t');
        while (it.next()) |field| {
            if (nf < 5) {
                fields[nf] = field;
            }
            nf += 1;
        }
        if (nf != 5) {
            std.debug.print("digests.tsv: bad line {s}\n", .{line});
            failures += 1;
            continue;
        }
        const mode = std.fmt.parseInt(usize, fields[1], 10) catch @panic("digests.tsv: mode");
        const count = std.fmt.parseInt(i64, fields[2], 10) catch @panic("digests.tsv: count");
        const seed = std.fmt.parseInt(u64, fields[3], 10) catch @panic("digests.tsv: seed");
        var gotBuf: [16]u8 = undefined;
        const got = std.fmt.bufPrint(&gotBuf, "{x:0>16}", .{digestLine(fields[0], mode, count, seed)}) catch @panic("digest buffer");
        if (record or eql(fields[4], "-")) {
            std.debug.print("{s}\t{s}\t{s}\t{s}\t{s}\n", .{ fields[0], fields[1], fields[2], fields[3], got });
            continue;
        }
        if (!eql(got, fields[4])) {
            std.debug.print("FAIL digest {s} mode {s}: expected {s}, got {s}\n", .{ fields[0], fields[1], fields[4], got });
            failures += 1;
        }
        checked += 1;
    }
    try std.testing.expect(record or (checked > 0));
    try std.testing.expectEqual(@as(usize, 0), failures);
}
