// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Barrel over the package-internal engine: the single place the public wrapper
//! reaches into `core/`. Re-exports exactly the `d128_*` boundary functions,
//! value types, and codes the wrapper forwards to — nothing else is surfaced, so
//! the engine stays internal (D-Z1). Zig 0.16 has no `usingnamespace`, so each
//! symbol is bound explicitly; that list *is* the wrapper's dependency contract.

// MARK: - Value types + codes

const dmod = @import("../core/d128.zig");
pub const D128 = dmod.D128;
pub const D128_QNAN0 = dmod.D128_QNAN0;
pub const D128_SNAN0 = dmod.D128_SNAN0;
pub const D128_POS_INFINITY = dmod.D128_POS_INFINITY;
pub const D128_ZERO = dmod.D128_ZERO;

pub const U128 = @import("../primitive/u128.zig").U128;
pub const Round = @import("../core/round.zig").Round;
pub const Flags = @import("../core/flags.zig").Flags;
pub const Context = @import("../core/context.zig").Context;

// MARK: - d128.zig (value queries, construction, classification)

pub const d128_fromInt64 = dmod.d128_fromInt64;
pub const d128_fromUInt64 = dmod.d128_fromUInt64;
pub const d128_isNaN = dmod.d128_isNaN;
pub const d128_isSignaling = dmod.d128_isSignaling;
pub const d128_isFinite = dmod.d128_isFinite;
pub const d128_isInfinite = dmod.d128_isInfinite;
pub const d128_isZero = dmod.d128_isZero;
pub const d128_isSignMinus = dmod.d128_isSignMinus;
pub const d128_isNormal = dmod.d128_isNormal;
pub const d128_isSubnormal = dmod.d128_isSubnormal;
pub const d128_isCanonical = dmod.d128_isCanonical;
pub const d128_ieeeClass = dmod.d128_ieeeClass;
pub const CLASS_SIGNALING_NAN = dmod.CLASS_SIGNALING_NAN;
pub const CLASS_QUIET_NAN = dmod.CLASS_QUIET_NAN;
pub const CLASS_NEGATIVE_INFINITY = dmod.CLASS_NEGATIVE_INFINITY;
pub const CLASS_NEGATIVE_NORMAL = dmod.CLASS_NEGATIVE_NORMAL;
pub const CLASS_NEGATIVE_SUBNORMAL = dmod.CLASS_NEGATIVE_SUBNORMAL;
pub const CLASS_NEGATIVE_ZERO = dmod.CLASS_NEGATIVE_ZERO;
pub const CLASS_POSITIVE_ZERO = dmod.CLASS_POSITIVE_ZERO;
pub const CLASS_POSITIVE_SUBNORMAL = dmod.CLASS_POSITIVE_SUBNORMAL;
pub const CLASS_POSITIVE_NORMAL = dmod.CLASS_POSITIVE_NORMAL;
pub const CLASS_POSITIVE_INFINITY = dmod.CLASS_POSITIVE_INFINITY;

// MARK: - Non-computational (abs / negate / copySign)

const ncmod = @import("../core/d128_non_computational.zig");
pub const d128_abs = ncmod.d128_abs;
pub const d128_negate = ncmod.d128_negate;
pub const d128_copySign = ncmod.d128_copySign;

// MARK: - Arithmetic (tte / rnd / ctx)

const add = @import("../core/d128_arith_add.zig");
const sub = @import("../core/d128_arith_sub.zig");
pub const d128_add_tte = add.d128_add_tte;
pub const d128_subtract_tte = sub.d128_subtract_tte;
pub const d128_add_rnd = add.d128_add_rnd;
pub const d128_subtract_rnd = sub.d128_subtract_rnd;
pub const d128_add_ctx = add.d128_add_ctx;
pub const d128_subtract_ctx = sub.d128_subtract_ctx;

const mulmod = @import("../core/d128_arith_mul.zig");
pub const d128_multiply_tte = mulmod.d128_multiply_tte;
pub const d128_multiply_rnd = mulmod.d128_multiply_rnd;
pub const d128_multiply_ctx = mulmod.d128_multiply_ctx;
pub const d128_square_tte = mulmod.d128_square_tte;
pub const d128_square_rnd = mulmod.d128_square_rnd;
pub const d128_square_ctx = mulmod.d128_square_ctx;

const divmod = @import("../core/d128_arith_div.zig");
pub const d128_divide_tte = divmod.d128_divide_tte;
pub const d128_divide_rnd = divmod.d128_divide_rnd;
pub const d128_divide_ctx = divmod.d128_divide_ctx;
pub const d128_divideInteger = divmod.d128_divideInteger;
pub const d128_divideInteger_ctx = divmod.d128_divideInteger_ctx;
pub const d128_remainderTrunc = divmod.d128_remainderTrunc;
pub const d128_remainderTrunc_ctx = divmod.d128_remainderTrunc_ctx;
pub const d128_remainderNear = divmod.d128_remainderNear;
pub const d128_remainderNear_ctx = divmod.d128_remainderNear_ctx;

const fmamod = @import("../core/d128_arith_fma.zig");
pub const d128_fma_tte = fmamod.d128_fma_tte;
pub const d128_fma_rnd = fmamod.d128_fma_rnd;
pub const d128_fma_ctx = fmamod.d128_fma_ctx;

// MARK: - Compare (quiet predicates + partial three-way)

const cmpmod = @import("../core/d128_arith_compare.zig");
pub const d128_cmp754Quiet = cmpmod.d128_cmp754Quiet;
pub const d128_cmp754Quiet_ctx = cmpmod.d128_cmp754Quiet_ctx;
pub const d128_cmp754Signaling_ctx = cmpmod.d128_cmp754Signaling_ctx;
pub const d128_isEqual = cmpmod.d128_isEqual;
pub const d128_isLess = cmpmod.d128_isLess;
pub const d128_isLessEqual = cmpmod.d128_isLessEqual;
pub const d128_isUnordered = cmpmod.d128_isUnordered;
pub const d128_isNotEqual = cmpmod.d128_isNotEqual;
pub const d128_isGreater = cmpmod.d128_isGreater;
pub const d128_isGreaterEqual = cmpmod.d128_isGreaterEqual;
pub const d128_isOrdered = cmpmod.d128_isOrdered;
pub const d128_isNotGreater = cmpmod.d128_isNotGreater;
pub const d128_isNotLess = cmpmod.d128_isNotLess;
pub const d128_isGreaterUnordered = cmpmod.d128_isGreaterUnordered;
pub const d128_isLessUnordered = cmpmod.d128_isLessUnordered;
pub const d128_isEqualSignaling_ctx = cmpmod.d128_isEqualSignaling_ctx;
pub const d128_isNotEqualSignaling_ctx = cmpmod.d128_isNotEqualSignaling_ctx;
pub const d128_isLessSignaling_ctx = cmpmod.d128_isLessSignaling_ctx;
pub const d128_isLessEqualSignaling_ctx = cmpmod.d128_isLessEqualSignaling_ctx;
pub const d128_isGreaterSignaling_ctx = cmpmod.d128_isGreaterSignaling_ctx;
pub const d128_isGreaterEqualSignaling_ctx = cmpmod.d128_isGreaterEqualSignaling_ctx;
pub const d128_isUnorderedSignaling_ctx = cmpmod.d128_isUnorderedSignaling_ctx;
pub const d128_isOrderedSignaling_ctx = cmpmod.d128_isOrderedSignaling_ctx;
pub const d128_isNotGreaterSignaling_ctx = cmpmod.d128_isNotGreaterSignaling_ctx;
pub const d128_isNotLessSignaling_ctx = cmpmod.d128_isNotLessSignaling_ctx;
pub const d128_isGreaterUnorderedSignaling_ctx = cmpmod.d128_isGreaterUnorderedSignaling_ctx;
pub const d128_isLessUnorderedSignaling_ctx = cmpmod.d128_isLessUnorderedSignaling_ctx;

// MARK: - Transcendental / power math (tte + rnd + ctx)

const sqrtmod = @import("../core/d128_sqrt.zig");
pub const d128_sqrt_tte = sqrtmod.d128_sqrt_tte;
pub const d128_sqrt_rnd = sqrtmod.d128_sqrt_rnd;
pub const d128_sqrt_ctx = sqrtmod.d128_sqrt_ctx;

const rsqrtmod = @import("../core/d128_rsqrt.zig");
pub const d128_rSqrt_tte = rsqrtmod.d128_rSqrt_tte;
pub const d128_rSqrt_rnd = rsqrtmod.d128_rSqrt_rnd;
pub const d128_rSqrt_ctx = rsqrtmod.d128_rSqrt_ctx;

const hypotmod = @import("../core/d128_hypot.zig");
pub const d128_hypot_tte = hypotmod.d128_hypot_tte;
pub const d128_hypot_rnd = hypotmod.d128_hypot_rnd;
pub const d128_hypot_ctx = hypotmod.d128_hypot_ctx;

const hyperbolicmod = @import("../core/d128_hyperbolic.zig");
pub const d128_sinh_tte = hyperbolicmod.d128_sinh_tte;
pub const d128_sinh_rnd = hyperbolicmod.d128_sinh_rnd;
pub const d128_sinh_ctx = hyperbolicmod.d128_sinh_ctx;
pub const d128_cosh_tte = hyperbolicmod.d128_cosh_tte;
pub const d128_cosh_rnd = hyperbolicmod.d128_cosh_rnd;
pub const d128_cosh_ctx = hyperbolicmod.d128_cosh_ctx;
pub const d128_tanh_tte = hyperbolicmod.d128_tanh_tte;
pub const d128_tanh_rnd = hyperbolicmod.d128_tanh_rnd;
pub const d128_tanh_ctx = hyperbolicmod.d128_tanh_ctx;
pub const d128_asinh_tte = hyperbolicmod.d128_asinh_tte;
pub const d128_asinh_rnd = hyperbolicmod.d128_asinh_rnd;
pub const d128_asinh_ctx = hyperbolicmod.d128_asinh_ctx;
pub const d128_acosh_tte = hyperbolicmod.d128_acosh_tte;
pub const d128_acosh_rnd = hyperbolicmod.d128_acosh_rnd;
pub const d128_acosh_ctx = hyperbolicmod.d128_acosh_ctx;
pub const d128_atanh_tte = hyperbolicmod.d128_atanh_tte;
pub const d128_atanh_rnd = hyperbolicmod.d128_atanh_rnd;
pub const d128_atanh_ctx = hyperbolicmod.d128_atanh_ctx;

const trigmod = @import("../core/d128_trig.zig");
pub const d128_sin_tte = trigmod.d128_sin_tte;
pub const d128_sin_rnd = trigmod.d128_sin_rnd;
pub const d128_sin_ctx = trigmod.d128_sin_ctx;
pub const d128_cos_tte = trigmod.d128_cos_tte;
pub const d128_cos_rnd = trigmod.d128_cos_rnd;
pub const d128_cos_ctx = trigmod.d128_cos_ctx;
pub const d128_tan_tte = trigmod.d128_tan_tte;
pub const d128_tan_rnd = trigmod.d128_tan_rnd;
pub const d128_tan_ctx = trigmod.d128_tan_ctx;

const trigpimod = @import("../core/d128_trig_pi.zig");
pub const d128_sinPi_tte = trigpimod.d128_sinPi_tte;
pub const d128_sinPi_rnd = trigpimod.d128_sinPi_rnd;
pub const d128_sinPi_ctx = trigpimod.d128_sinPi_ctx;
pub const d128_cosPi_tte = trigpimod.d128_cosPi_tte;
pub const d128_cosPi_rnd = trigpimod.d128_cosPi_rnd;
pub const d128_cosPi_ctx = trigpimod.d128_cosPi_ctx;
pub const d128_tanPi_tte = trigpimod.d128_tanPi_tte;
pub const d128_tanPi_rnd = trigpimod.d128_tanPi_rnd;
pub const d128_tanPi_ctx = trigpimod.d128_tanPi_ctx;

const inversetrigmod = @import("../core/d128_inverse_trig.zig");
pub const d128_asin_tte = inversetrigmod.d128_asin_tte;
pub const d128_asin_rnd = inversetrigmod.d128_asin_rnd;
pub const d128_asin_ctx = inversetrigmod.d128_asin_ctx;
pub const d128_acos_tte = inversetrigmod.d128_acos_tte;
pub const d128_acos_rnd = inversetrigmod.d128_acos_rnd;
pub const d128_acos_ctx = inversetrigmod.d128_acos_ctx;
pub const d128_atan_tte = inversetrigmod.d128_atan_tte;
pub const d128_atan_rnd = inversetrigmod.d128_atan_rnd;
pub const d128_atan_ctx = inversetrigmod.d128_atan_ctx;
pub const d128_atan2_tte = inversetrigmod.d128_atan2_tte;
pub const d128_atan2_rnd = inversetrigmod.d128_atan2_rnd;
pub const d128_atan2_ctx = inversetrigmod.d128_atan2_ctx;
pub const d128_asinPi_tte = inversetrigmod.d128_asinPi_tte;
pub const d128_asinPi_rnd = inversetrigmod.d128_asinPi_rnd;
pub const d128_asinPi_ctx = inversetrigmod.d128_asinPi_ctx;
pub const d128_acosPi_tte = inversetrigmod.d128_acosPi_tte;
pub const d128_acosPi_rnd = inversetrigmod.d128_acosPi_rnd;
pub const d128_acosPi_ctx = inversetrigmod.d128_acosPi_ctx;
pub const d128_atanPi_tte = inversetrigmod.d128_atanPi_tte;
pub const d128_atanPi_rnd = inversetrigmod.d128_atanPi_rnd;
pub const d128_atanPi_ctx = inversetrigmod.d128_atanPi_ctx;
pub const d128_atan2Pi_tte = inversetrigmod.d128_atan2Pi_tte;
pub const d128_atan2Pi_rnd = inversetrigmod.d128_atan2Pi_rnd;
pub const d128_atan2Pi_ctx = inversetrigmod.d128_atan2Pi_ctx;

const expmod = @import("../core/d128_exp.zig");
pub const d128_exp_tte = expmod.d128_exp_tte;
pub const d128_exp10_tte = expmod.d128_exp10_tte;
pub const d128_exp_rnd = expmod.d128_exp_rnd;
pub const d128_exp10_rnd = expmod.d128_exp10_rnd;
pub const d128_exp_ctx = expmod.d128_exp_ctx;
pub const d128_exp10_ctx = expmod.d128_exp10_ctx;
pub const d128_exp2_tte = expmod.d128_exp2_tte;
pub const d128_exp2_rnd = expmod.d128_exp2_rnd;
pub const d128_exp2_ctx = expmod.d128_exp2_ctx;

const logmod = @import("../core/d128_log.zig");
pub const d128_log_tte = logmod.d128_log_tte;
pub const d128_log10_tte = logmod.d128_log10_tte;
pub const d128_log_rnd = logmod.d128_log_rnd;
pub const d128_log10_rnd = logmod.d128_log10_rnd;
pub const d128_log_ctx = logmod.d128_log_ctx;
pub const d128_log10_ctx = logmod.d128_log10_ctx;
pub const d128_log2_tte = logmod.d128_log2_tte;
pub const d128_log2_rnd = logmod.d128_log2_rnd;
pub const d128_log2_ctx = logmod.d128_log2_ctx;

const logp1mod = @import("../core/d128_logp1_expm1.zig");
pub const d128_logp1_tte = logp1mod.d128_logp1_tte;
pub const d128_logp1_rnd = logp1mod.d128_logp1_rnd;
pub const d128_logp1_ctx = logp1mod.d128_logp1_ctx;
pub const d128_log2p1_tte = logp1mod.d128_log2p1_tte;
pub const d128_log2p1_rnd = logp1mod.d128_log2p1_rnd;
pub const d128_log2p1_ctx = logp1mod.d128_log2p1_ctx;
pub const d128_log10p1_tte = logp1mod.d128_log10p1_tte;
pub const d128_log10p1_rnd = logp1mod.d128_log10p1_rnd;
pub const d128_log10p1_ctx = logp1mod.d128_log10p1_ctx;
pub const d128_expm1_tte = logp1mod.d128_expm1_tte;
pub const d128_expm1_rnd = logp1mod.d128_expm1_rnd;
pub const d128_expm1_ctx = logp1mod.d128_expm1_ctx;
pub const d128_exp10m1_tte = logp1mod.d128_exp10m1_tte;
pub const d128_exp10m1_rnd = logp1mod.d128_exp10m1_rnd;
pub const d128_exp10m1_ctx = logp1mod.d128_exp10m1_ctx;
pub const d128_exp2m1_tte = logp1mod.d128_exp2m1_tte;
pub const d128_exp2m1_rnd = logp1mod.d128_exp2m1_rnd;
pub const d128_exp2m1_ctx = logp1mod.d128_exp2m1_ctx;

const powmod = @import("../core/d128_pow.zig");
pub const d128_pow_tte = powmod.d128_pow_tte;
pub const d128_pow_rnd = powmod.d128_pow_rnd;
pub const d128_pow_ctx = powmod.d128_pow_ctx;

const powrmod = @import("../core/d128_powr.zig");
pub const d128_powr_tte = powrmod.d128_powr_tte;
pub const d128_powr_rnd = powrmod.d128_powr_rnd;
pub const d128_powr_ctx = powrmod.d128_powr_ctx;

const pownmod = @import("../core/d128_pown.zig");
pub const d128_pown_tte = pownmod.d128_pown_tte;
pub const d128_pown_rnd = pownmod.d128_pown_rnd;
pub const d128_pown_ctx = pownmod.d128_pown_ctx;

const rootnmod = @import("../core/d128_rootn.zig");
pub const d128_rootn_tte = rootnmod.d128_rootn_tte;
pub const d128_rootn_rnd = rootnmod.d128_rootn_rnd;
pub const d128_rootn_ctx = rootnmod.d128_rootn_ctx;

const compoundmod = @import("../core/d128_compound.zig");
pub const d128_compound_tte = compoundmod.d128_compound_tte;
pub const d128_compound_rnd = compoundmod.d128_compound_rnd;
pub const d128_compound_ctx = compoundmod.d128_compound_ctx;

// MARK: - Print / parse

const printmod = @import("../core/d128_print.zig");
pub const d128_format = printmod.d128_format;

const parsemod = @import("../core/d128_parse.zig");
pub const d128_parse = parsemod.d128_parse;
pub const d128_parseOrNaN = parsemod.d128_parseOrNaN;
pub const d128_parse_ctx = parsemod.d128_parse_ctx;

// MARK: - Interchange (BID / DPD)

const bidmod = @import("../core/d128_codec_bid.zig");
pub const d128_from_bid128 = bidmod.d128_from_bid128;
pub const d128_to_bid128 = bidmod.d128_to_bid128;
pub const d128_from_bid64 = bidmod.d128_from_bid64;

const dpdmod = @import("../core/d128_codec_dpd.zig");
pub const d128_from_dpd128 = dpdmod.d128_from_dpd128;
pub const d128_to_dpd128 = dpdmod.d128_to_dpd128;
pub const d128_from_dpd64 = dpdmod.d128_from_dpd64;

// MARK: - logB / scaleB / quantum / quantize

const lsmod = @import("../core/d128_logb_scaleb.zig");
pub const d128_logB_ctxnull = lsmod.d128_logB_ctxnull;
pub const d128_scaleB_ctxnull = lsmod.d128_scaleB_ctxnull;
pub const d128_fromInt64QExp_ctxnull = lsmod.d128_fromInt64QExp_ctxnull;
pub const d128_isSameQuantum = lsmod.d128_isSameQuantum;
pub const d128_quantumInt_ctxnull = lsmod.d128_quantumInt_ctxnull;
pub const d128_quantize_tte = lsmod.d128_quantize_tte;
pub const d128_quantize_rnd = lsmod.d128_quantize_rnd;
pub const d128_quantize_ctx = lsmod.d128_quantize_ctx;

// MARK: - Strip trailing zeros

const stripmod = @import("../core/d128_strip_trailing_zeros.zig");
pub const d128_stripTrailingZeros = stripmod.d128_stripTrailingZeros;
pub const d128_stripTrailingZeros_ctx = stripmod.d128_stripTrailingZeros_ctx;

// MARK: - Adjacent values

const nudmod = @import("../core/d128_next_up_down.zig");
pub const d128_nextUp_ctxnull = nudmod.d128_nextUp_ctxnull;
pub const d128_nextDown_ctxnull = nudmod.d128_nextDown_ctxnull;

// MARK: - Round to integral + integer conversion

const tointmod = @import("../core/d128_to_integral.zig");
pub const d128_roundToIntegral_rnd = tointmod.d128_roundToIntegral_rnd;
pub const d128_roundToIntegralSignalInexact = tointmod.d128_roundToIntegralSignalInexact;
pub const d128_roundToIntegralTowardZero = tointmod.d128_roundToIntegralTowardZero;
pub const d128_fitsInt64 = tointmod.d128_fitsInt64;
pub const d128_fitsUInt64 = tointmod.d128_fitsUInt64;
pub const d128_toUInt64TiesToEven_ctxnull = tointmod.d128_toUInt64TiesToEven_ctxnull;
pub const d128_toUInt64TiesToAway_ctxnull = tointmod.d128_toUInt64TiesToAway_ctxnull;
pub const d128_toUInt64TowardZero_ctxnull = tointmod.d128_toUInt64TowardZero_ctxnull;
pub const d128_toUInt64TowardPositive_ctxnull = tointmod.d128_toUInt64TowardPositive_ctxnull;
pub const d128_toUInt64TowardNegative_ctxnull = tointmod.d128_toUInt64TowardNegative_ctxnull;
pub const d128_toUInt64TiesToEvenSignalInexact_ctxnull = tointmod.d128_toUInt64TiesToEvenSignalInexact_ctxnull;
pub const d128_toUInt64TiesToAwaySignalInexact_ctxnull = tointmod.d128_toUInt64TiesToAwaySignalInexact_ctxnull;
pub const d128_toUInt64TowardZeroSignalInexact_ctxnull = tointmod.d128_toUInt64TowardZeroSignalInexact_ctxnull;
pub const d128_toUInt64TowardPositiveSignalInexact_ctxnull = tointmod.d128_toUInt64TowardPositiveSignalInexact_ctxnull;
pub const d128_toUInt64TowardNegativeSignalInexact_ctxnull = tointmod.d128_toUInt64TowardNegativeSignalInexact_ctxnull;
pub const d128_toInt64TiesToEven_ctxnull = tointmod.d128_toInt64TiesToEven_ctxnull;
pub const d128_toInt64TiesToAway_ctxnull = tointmod.d128_toInt64TiesToAway_ctxnull;
pub const d128_toInt64TowardZero_ctxnull = tointmod.d128_toInt64TowardZero_ctxnull;
pub const d128_toInt64TowardPositive_ctxnull = tointmod.d128_toInt64TowardPositive_ctxnull;
pub const d128_toInt64TowardNegative_ctxnull = tointmod.d128_toInt64TowardNegative_ctxnull;
pub const d128_toInt64TiesToEvenSignalInexact_ctxnull = tointmod.d128_toInt64TiesToEvenSignalInexact_ctxnull;
pub const d128_toInt64TiesToAwaySignalInexact_ctxnull = tointmod.d128_toInt64TiesToAwaySignalInexact_ctxnull;
pub const d128_toInt64TowardZeroSignalInexact_ctxnull = tointmod.d128_toInt64TowardZeroSignalInexact_ctxnull;
pub const d128_toInt64TowardPositiveSignalInexact_ctxnull = tointmod.d128_toInt64TowardPositiveSignalInexact_ctxnull;
pub const d128_toInt64TowardNegativeSignalInexact_ctxnull = tointmod.d128_toInt64TowardNegativeSignalInexact_ctxnull;
pub const d128_toInt64_rnd_ctxnull = tointmod.d128_toInt64_rnd_ctxnull;
pub const d128_toInt64SignalInexact_rnd_ctxnull = tointmod.d128_toInt64SignalInexact_rnd_ctxnull;
pub const d128_toUInt64_rnd_ctxnull = tointmod.d128_toUInt64_rnd_ctxnull;
pub const d128_toUInt64SignalInexact_rnd_ctxnull = tointmod.d128_toUInt64SignalInexact_rnd_ctxnull;

// MARK: - Min / max (NaN-propagating + NaN-ignoring Number forms)

const mmxmod = @import("../core/d128_min_max.zig");
const mmxmodctx = @import("../core/d128_ctx_min_max.zig");
pub const d128_minimum = mmxmod.d128_minimum;
pub const d128_maximum = mmxmod.d128_maximum;
pub const d128_minimumMagnitude = mmxmod.d128_minimumMagnitude;
pub const d128_maximumMagnitude = mmxmod.d128_maximumMagnitude;
pub const d128_minimumNumber = mmxmod.d128_minimumNumber;
pub const d128_maximumNumber = mmxmod.d128_maximumNumber;
pub const d128_minimumMagnitudeNumber = mmxmod.d128_minimumMagnitudeNumber;
pub const d128_maximumMagnitudeNumber = mmxmod.d128_maximumMagnitudeNumber;
pub const d128_minimumNumber_ctx = mmxmodctx.d128_minimumNumber_ctx;
pub const d128_maximumNumber_ctx = mmxmodctx.d128_maximumNumber_ctx;
pub const d128_minimumMagnitudeNumber_ctx = mmxmodctx.d128_minimumMagnitudeNumber_ctx;
pub const d128_maximumMagnitudeNumber_ctx = mmxmodctx.d128_maximumMagnitudeNumber_ctx;
pub const d128_minimum_ctx = mmxmodctx.d128_minimum_ctx;
pub const d128_maximum_ctx = mmxmodctx.d128_maximum_ctx;
pub const d128_minimumMagnitude_ctx = mmxmodctx.d128_minimumMagnitude_ctx;
pub const d128_maximumMagnitude_ctx = mmxmodctx.d128_maximumMagnitude_ctx;

// MARK: - Total order

const tordmod = @import("../core/d128_total_order.zig");
pub const d128_isTotallyOrdered = tordmod.d128_isTotallyOrdered;
pub const d128_isTotallyOrderedMag = tordmod.d128_isTotallyOrderedMag;

// MARK: - BasicFinance (compositions of the core ops — Finance.md)

const finmod = @import("../core/basic_finance.zig");
pub const AmortizationRow = finmod.AmortizationRow;
pub const d128_simpleInterest_tte = finmod.d128_simpleInterest_tte;
pub const d128_compoundInterest_tte = finmod.d128_compoundInterest_tte;
pub const d128_effectiveAnnualRate_tte = finmod.d128_effectiveAnnualRate_tte;
pub const d128_mortgagePayment_tte = finmod.d128_mortgagePayment_tte;
pub const d128_amortizationSchedule_tte = finmod.d128_amortizationSchedule_tte;
pub const d128_presentValueAnnuity_tte = finmod.d128_presentValueAnnuity_tte;
pub const d128_futureValueAnnuity_tte = finmod.d128_futureValueAnnuity_tte;
pub const d128_presentValue_tte = finmod.d128_presentValue_tte;
pub const d128_futureValue_tte = finmod.d128_futureValue_tte;
pub const d128_cagr_tte = finmod.d128_cagr_tte;
pub const d128_npv_tte = finmod.d128_npv_tte;
pub const d128_irr_tte = finmod.d128_irr_tte;
pub const d128_mirr_tte = finmod.d128_mirr_tte;

// MARK: - d128_hash_key.zig (canonical hash key, WrapperLayer.md Section 4.2)

const hkmod = @import("../core/d128_hash_key.zig");
pub const d128_hash64 = hkmod.d128_hash64;
