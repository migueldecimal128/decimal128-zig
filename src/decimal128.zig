// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! decimal128 — native Zig port (9th implementation). Module root.
//!
//! Per D-Z1 the root re-exports only the public wrapper; the Primitive and Core
//! engines are imported internally but not surfaced here.

const std = @import("std");

// MARK: - Public API (the only surface callers see — D-Z1 / D-Z4)

const wrapper = @import("wrapper/decimal128.zig");
pub const Decimal128 = wrapper.Decimal128;
pub const Rounding = wrapper.Rounding;
pub const DecimalContext = wrapper.DecimalContext;

const enums = @import("wrapper/enums.zig");
pub const DecimalComparison = enums.DecimalComparison;
pub const DecimalStyle = enums.DecimalStyle;
pub const DecimalFlags = enums.DecimalFlags;
pub const DecimalClass = enums.DecimalClass;

const financemod = @import("wrapper/finance.zig");
pub const Finance = financemod.Finance;
pub const AmortizationRow = financemod.AmortizationRow;

// Test reference list (D-Z10): `_ = @import(...)` forces each internal file to
// be analyzed so its in-file `test` blocks are collected by `zig build test`.
// Grows one line per file as waves land.
test {
    _ = @import("verify.zig");
    // Tests, by the Swift reference's test files (src/tests/)
    _ = @import("tests/tier0_test.zig");
    _ = @import("tests/u128_arith_test.zig");
    _ = @import("tests/residue_test.zig");
    _ = @import("tests/primitive_tables_test.zig");
    _ = @import("tests/u128_div10_test.zig");
    _ = @import("tests/u128_div_rem_test.zig");
    _ = @import("tests/div192_test.zig");
    _ = @import("tests/barrett_div_rem_pow10_test.zig");
    _ = @import("tests/u256_div_test.zig");
    _ = @import("tests/u256_div_pow10_test.zig");
    _ = @import("tests/u256_div_mg_test.zig");
    _ = @import("tests/reciprocal_div_mg_test.zig");
    _ = @import("tests/round_and_finalize128_test.zig");
    _ = @import("tests/round_and_finalize256_test.zig");
    _ = @import("tests/round05_up_test.zig");
    _ = @import("tests/round_up_test.zig");
    _ = @import("tests/bid128_round_trip_test.zig");
    _ = @import("tests/dpd128_round_trip_test.zig");
    _ = @import("tests/bid64_decode_test.zig");
    _ = @import("tests/dpd64_decode_test.zig");
    _ = @import("tests/bexp_min_max_test.zig");
    _ = @import("tests/d128_sqrt_test.zig");
    _ = @import("tests/fits_int64_test.zig");
    _ = @import("tests/to_uint64_test.zig");
    _ = @import("tests/non_finite_payload_test.zig");
    _ = @import("tests/parse_residual_test.zig");
    _ = @import("tests/finance_test.zig");
    _ = @import("tests/golden_log_exp_test.zig");
    _ = @import("tests/dpd64_telco_test.zig");
    _ = @import("tests/d48_gap_lines_test.zig");
    _ = @import("tests/result_digest_test.zig");
    _ = @import("tests/nan_paren_payload_test.zig");
    _ = @import("tests/rosetta_coverage_test.zig");
    _ = @import("tests/rosetta_runner_test.zig");
    _ = @import("tests/wrapper_rosetta_test.zig");
    _ = @import("tests/rosetta_native_test.zig");
    _ = @import("tests/rosetta_parsers_test.zig");
    _ = @import("tests/resource_load_test.zig");
    _ = @import("tests/decimal128_wrapper_test.zig");
    _ = @import("tests/from_int64_qexp_test.zig");
    _ = @import("tests/format_8_digit_path_test.zig");
    _ = @import("tests/finance_wrapper_test.zig");
    _ = @import("tests/quiet_comparison_test.zig");
    _ = @import("tests/hash_test.zig");
    _ = @import("tests/compare_family_test.zig");
    _ = @import("tests/quantize_rnd_test.zig");
    _ = @import("tests/quantize_coarser_test.zig");
    _ = @import("tests/u256_add_sub_test.zig");
    _ = @import("tests/u256_mul_test.zig");
    _ = @import("tests/u256_shift_test.zig");
    _ = @import("tests/u256_div_rem64_test.zig");
    _ = @import("tests/calc_bit_len_digit_len_test.zig");
    _ = @import("tests/mul_pow10_test.zig");
    _ = @import("tests/u128_strip_trailing_zero_digits_test.zig");
    _ = @import("tests/div_pow10_recip_mul128_test.zig");
    _ = @import("tests/u256_parse_print_test.zig");
    _ = @import("tests/trivial_test.zig");
    _ = @import("tests/div_pow10_recip_mul192_test.zig");
    _ = @import("tests/div_pow10_recip_mul256_test.zig");
    // Primitive wave 1
    _ = @import("primitive/tier0.zig");
    _ = @import("primitive/u128.zig");
    _ = @import("primitive/u128_arith.zig");
    _ = @import("primitive/diff128_swap.zig");
    _ = @import("primitive/quot128_rem64.zig");
    _ = @import("primitive/quot128_rem128.zig");
    _ = @import("primitive/quot128_residue.zig");
    _ = @import("primitive/residue.zig");
    _ = @import("primitive/primitive_tables.zig");
    _ = @import("primitive/u128_divrem.zig");
    // Primitive wave 2
    _ = @import("primitive/u256.zig");
    _ = @import("primitive/diff256_swap.zig");
    _ = @import("primitive/quot256_rem64.zig");
    _ = @import("primitive/quot256_rem128.zig");
    _ = @import("primitive/quot256_residue.zig");
    _ = @import("primitive/u256_addsub.zig");
    _ = @import("primitive/u256_mul.zig");
    _ = @import("primitive/u256_divrem64.zig");
    _ = @import("primitive/calc_bit_len_digit_len.zig");
    // Primitive wave 3
    _ = @import("primitive/quot64_rem64.zig");
    _ = @import("primitive/quot64_rem128.zig");
    _ = @import("primitive/barrett_step.zig");
    _ = @import("primitive/div_magic.zig");
    _ = @import("primitive/mul_pow10.zig");
    _ = @import("primitive/div_pow10_recipmul128.zig");
    // Primitive wave 4
    _ = @import("primitive/div_pow10_recipmul256_tables.zig");
    _ = @import("primitive/div_pow10_recipmul256.zig");
    _ = @import("primitive/div_pow10_recipmul192_tables.zig");
    _ = @import("primitive/div_pow10_recipmul192.zig");
    _ = @import("primitive/div_pow10_barrett.zig");
    // Primitive wave 5
    _ = @import("primitive/stripped128_strip_count.zig");
    _ = @import("primitive/u128_strip.zig");
    _ = @import("primitive/reciprocal_div_mg.zig");
    _ = @import("primitive/u256_div_mg.zig");
    // Core wave A — enums, Flags, Round (Residue-core helpers live in primitive/residue.zig)
    _ = @import("core/exception754.zig");
    _ = @import("core/invalid_cause.zig");
    _ = @import("core/parse_status.zig");
    _ = @import("core/flags.zig");
    _ = @import("core/round.zig");
    _ = @import("core/round05_up.zig");
    // Core wave B — the D128 value type
    _ = @import("core/d128.zig");
    _ = @import("core/d128_non_computational.zig");
    // Core wave C — DivPow10 dispatch
    _ = @import("core/div_pow10.zig");
    // Core wave D — Context, Finalize (the rounding heart)
    _ = @import("core/context.zig");
    _ = @import("core/finalize.zig");
    _ = @import("core/finalize_tte.zig");
    // Core wave E — U256Div/U256Sqrt
    _ = @import("primitive/u256_div.zig");
    _ = @import("core/u256_sqrt.zig");
    // Core wave F — D128 arithmetic + IEEE compare
    _ = @import("core/comparison754.zig");
    _ = @import("core/bexp_minmax.zig");
    _ = @import("core/d128_arith_compare.zig");
    _ = @import("core/d128_arith_mul.zig");
    _ = @import("core/d128_arith_add.zig");
    _ = @import("core/d128_arith_sub.zig");
    // Core wave G — divide / fma / sqrt / parse
    _ = @import("core/d128_constants.zig");
    _ = @import("core/d128_arith_fma.zig");
    _ = @import("core/d128_strip_trailing_zeros.zig");
    _ = @import("core/d128_sqrt.zig");
    _ = @import("core/d128_arith_div.zig");
    _ = @import("core/d128_parse.zig");
    // Core wave H — print + BID/DPD codec
    _ = @import("core/integer_parse_print.zig");
    _ = @import("core/d128_print.zig");
    _ = @import("core/d128_codec_bid.zig");
    _ = @import("core/d128_codec_dpd.zig");
    // Core wave I — deferred required ops
    _ = @import("core/d128_total_order.zig");
    _ = @import("core/d128_to_integral.zig");
    _ = @import("core/d128_logb_scaleb.zig");
    _ = @import("core/d128_next_up_down.zig");
    _ = @import("core/d128_ctx_min_max.zig");
    _ = @import("core/d128_min_max.zig");
    // Core wave J — §9 transcendental math
    _ = @import("core/d128_log.zig");
    _ = @import("core/d128_exp.zig");
    _ = @import("core/d128_pown.zig");
    _ = @import("core/d128_pow.zig");
    _ = @import("core/d128_powr.zig");
    _ = @import("core/d128_hypot.zig");
    _ = @import("core/d128_rsqrt.zig");
    _ = @import("core/d128_hyperbolic.zig");
    _ = @import("core/d128_trig.zig");
    _ = @import("core/d128_trig_pi.zig");
    _ = @import("core/d128_inverse_trig.zig");
    _ = @import("core/d128_rootn.zig");
    _ = @import("core/d128_compound.zig");
    _ = @import("core/d128_logp1_expm1.zig");
    _ = @import("core/multi_precision_elementary.zig");
    _ = @import("core/fixed_point_exp_log.zig");
    _ = @import("core/fixed_point_elementary.zig");
    _ = @import("core/d128_pow_fixed_point.zig");
    _ = @import("core/fixed_point_hyperbolic.zig");
    _ = @import("core/fixed_point_trig.zig");
    _ = @import("core/fixed_point_trig_tables.zig");
    _ = @import("core/base2_float_arithmetic.zig");
    _ = @import("core/base2_float_kernel.zig");
    _ = @import("core/base2_float_tables.zig");
    _ = @import("primitive/elementary_tables.zig");
    // Rosetta core conformance gate
    _ = @import("core/rosetta/dispatch.zig");
    _ = @import("core/rosetta/native_corpus.zig");
    // Core BasicFinance (compositions of the core ops — Finance.md)
    _ = @import("core/basic_finance.zig");
    // Public wrapper (D-Z4) + WrapperRosetta conformance gate + Finance namespace
    _ = @import("wrapper/enums.zig");
    _ = @import("wrapper/decimal128.zig");
    _ = @import("wrapper/finance.zig");
    _ = @import("wrapper/rosetta/wrapper_gate.zig");
}
