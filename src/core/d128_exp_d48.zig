//! exp / exp10 over the 48-digit D48 domain (D48ZigPrototypeWorkOrder.md Phase 3).
//! Line-for-line the D38 kernels in d128_exp.zig: range reduction, then
//! exp(r) = exp(r/8)^8 via the [12/12] Padé kernel (d48_exp_constants.zig) and
//! three squarings. exp's reduction uses ln10 at 90 digits in u320. Selected by
//! `-Dwide=d48`.

const std = @import("std");
const d = @import("d128.zig");
const D128 = d.D128;
const d48mod = @import("d48.zig");
const D48 = d48mod.D48;
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;
const Round = @import("round.zig").Round;
const residue = @import("../primitive/residue.zig");
const finalize = @import("finalize.zig");
const U128 = @import("../primitive/u128.zig").U128;
const U256 = @import("../primitive/u256.zig").U256;
const d48addsub = @import("d48_addsub.zig");
const d48div = @import("d48_div.zig");
const d48fma = @import("d48_fma.zig");
const d48round = @import("d48_round_to_integral.zig");
const ec = @import("d48_exp_constants.zig");
const lc = @import("d48_log_constants.zig");
const logd48 = @import("d128_log_d48.zig");
const n320 = @import("d48_u320_bridge.zig");
const decide = @import("d48_decide.zig");
const U320 = @import("../primitive/u320.zig").U320;

const INT64_MIN: i64 = std.math.minInt(i64);

const forceInexact = decide.d48_forceInexact;

fn transcendentalOverflow(rounding: Round, ctxnull: ?*Context) D128 {
    return finalize.finalizeOverflow_ctxnull(false, rounding, ctxnull);
}
fn transcendentalUnderflow(rounding: Round, ctxnull: ?*Context) D128 {
    return finalize.finalizeUnderflowFullySwamped(false, rounding, ctxnull);
}

/// exp(z)^8 scaled by 10^n, rounded once into decimal128.
pub fn finalizeScaled(e: D48, n: i64, rounding: Round, ctxnull: ?*Context) D128 {
    const result = finalize.finalize_256_ctxnull(false, d48mod.d48_qExp(e) + n, U256{ .v = d48mod.d48_u160(e).v }, residue.RESIDUE_EXACT, rounding, ctxnull);
    return forceInexact(result, ctxnull);
}

/// A D48 value z scaled by 10^n (exp/exp10 results before the final rounding).
pub const Scaled = struct { z: D48, n: i64 };

/// exp(x) = z·10^n via range reduction + [12/12] Padé of r/8 + three squarings.
/// The caller has checked sciExp(x) < 6.
pub fn expScaled_d48(x: D128) Scaled {
    const xd = logd48.d48_fromD128(x, d.d128_signFlag(x));

    // Range reduction: n = round(x/ln10), r = x − n·ln10 (ln10 at 90 digits).
    const nDec = d48round.d48_roundToIntegralTiesToAway(d48div.d48_divide(xd, lc.D48_LN10));
    const n = d48round.d48_toLongOrMin(nDec);
    var r = xd;
    if (n != 0) {
        const nMag: u320 = @intCast(if (n < 0) -n else n);
        const nLn10 = U320{ .v = ec.U320_LN10_WIDE_COEFF * nMag }; // < 10^96 for |n| <= 4.4e5
        r = d48fma.d48_addWide(d48mod.d48_signFlag(xd), d48mod.d48_qExp(xd), d48mod.d48_u320(xd), n > 0, ec.LN10_WIDE_QEXP, nLn10);
    }

    // exp(r) = exp(r/8)^8 — three squarings.
    const rPrime = d48div.d48_divide(r, ec.D48_EIGHT);
    var e = logd48.d48_padeEval(rPrime, &ec.padeExpPWeights, &ec.padeExpQWeights);
    e = d48mod.d48_square(e);
    e = d48mod.d48_square(e);
    e = d48mod.d48_square(e);
    return .{ .z = e, .n = n };
}

/// 10^xd = z·10^n for a non-integer xd with |round(xd)| <= 6200.
pub fn exp10Scaled_d48(xd: D48) Scaled {
    const nDec = d48round.d48_roundToIntegralTiesToAway(xd);
    const nLong = d48round.d48_toLongOrMin(nDec);
    const r = d48addsub.d48_subtract(xd, nDec);
    const rPrime = d48div.d48_divide(r, ec.D48_EIGHT);
    var z = logd48.d48_padeEval(rPrime, &ec.padeExp10PWeights, &ec.padeExp10QWeights);
    z = d48mod.d48_square(z);
    z = d48mod.d48_square(z);
    z = d48mod.d48_square(z);
    return .{ .z = z, .n = nLong };
}

/// 10^xd when it needs no kernel: an exact integer power, or certain overflow /
/// underflow. Null otherwise.
pub fn exp10Trivial(xd: D48, rounding: Round, ctxnull: ?*Context) ?D128 {
    const l = d48round.d48_toLongOrMin(xd);
    if (l != INT64_MIN) {
        if (l > 6144) return transcendentalOverflow(rounding, ctxnull);
        if (l < -6176) return transcendentalUnderflow(rounding, ctxnull);
        return finalize.finalize_128_ctxnull(false, l, U128{ .v = 1 }, residue.RESIDUE_EXACT, rounding, ctxnull);
    }
    const nLong = d48round.d48_toLongOrMin(d48round.d48_roundToIntegralTiesToAway(xd));
    if (nLong == INT64_MIN) {
        return if (d48mod.d48_signFlag(xd)) transcendentalUnderflow(rounding, ctxnull) else transcendentalOverflow(rounding, ctxnull);
    }
    if (nLong > 6200) return transcendentalOverflow(rounding, ctxnull);
    if (nLong < -6200) return transcendentalUnderflow(rounding, ctxnull);
    return null;
}

/// Error bound of the D48 exp / exp10 kernels in units of the last digit: Phase 2's
/// op-for-op simulation (kernel_budget.py) peaks near 40 units; the transc_vectors
/// test measures the real kernels. ×250 slack.
pub const E_EXP_D48: u320 = 10_000;

pub fn ambiguousScaled(s: Scaled, e: u320) bool {
    return decide.d48_ambiguous(d48mod.d48_u320(s.z), d48mod.d48_qExp(s.z) + s.n, U320{ .v = e });
}

pub fn expImplFNZ_d48(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    if (d.d128_sciExp(x) >= 6) {
        return if (d.d128_signFlag(x)) transcendentalUnderflow(rounding, ctxnull) else transcendentalOverflow(rounding, ctxnull);
    }
    const s = expScaled_d48(x);
    // Ambiguous: only the tiny-argument rule decides; otherwise round the D48 value.
    if (ambiguousScaled(s, E_EXP_D48) and (d.d128_sciExp(x) < decide.TINY_SCI_EXP)) {
        return forceInexact(decide.d48_onePlusTiny(!d.d128_signFlag(x), rounding, ctxnull), ctxnull);
    }
    return finalizeScaled(s.z, s.n, rounding, ctxnull);
}

/// 10^xd rounded once (used by tests and the D48 exp10 entry).
pub fn d128_exp10_from_d48(xd: D48, rounding: Round, ctxnull: ?*Context) D128 {
    if (exp10Trivial(xd, rounding, ctxnull)) |t| return t;
    const s = exp10Scaled_d48(xd);
    return finalizeScaled(s.z, s.n, rounding, ctxnull);
}

pub fn exp10ImplFNZ_d48(x: D128, rounding: Round, ctxnull: ?*Context) D128 {
    const xd = logd48.d48_fromD128(x, d.d128_signFlag(x));
    if (exp10Trivial(xd, rounding, ctxnull)) |t| return t;
    const s = exp10Scaled_d48(xd);
    if (ambiguousScaled(s, E_EXP_D48) and (d.d128_sciExp(x) < decide.TINY_SCI_EXP - 1)) {
        return forceInexact(decide.d48_onePlusTiny(!d.d128_signFlag(x), rounding, ctxnull), ctxnull);
    }
    return finalizeScaled(s.z, s.n, rounding, ctxnull);
}
