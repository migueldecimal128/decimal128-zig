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
    _ = @import("primitive/u256_text.zig");
    // Core wave A — enums, Flags, Round (Residue-core helpers live in primitive/residue.zig)
    _ = @import("core/exception754.zig");
    _ = @import("core/invalid_cause.zig");
    _ = @import("core/parse_status.zig");
    _ = @import("core/flags.zig");
    _ = @import("core/round.zig");
    // Core wave B — the D128 value type
    _ = @import("core/d128.zig");
    _ = @import("core/d128_non_computational.zig");
    // Core wave C — DivPow10 dispatch
    _ = @import("core/div_pow10.zig");
    // Core wave D — Context, D38, Finalize, D38Finalize (the rounding heart)
    _ = @import("core/context.zig");
    _ = @import("core/d38.zig");
    _ = @import("core/d38_finalize.zig");
    _ = @import("core/finalize.zig");
    // Core wave E — D38 arithmetic + U256Div/U256Sqrt
    _ = @import("primitive/u256_div.zig");
    _ = @import("primitive/div192_test.zig");
    _ = @import("core/u256_sqrt.zig");
    _ = @import("core/d38_compare.zig");
    _ = @import("core/d38_addsub.zig");
    _ = @import("core/d38_div.zig");
    _ = @import("core/d38_sqrt.zig");
    _ = @import("core/d38_fma.zig");
    _ = @import("core/d38_round_to_integral.zig");
    // D48 (D48ZigWorkOrder.md) — beside D38 until the Phase 4 switch
    _ = @import("primitive/u320.zig");
    _ = @import("primitive/u320_mul.zig");
    _ = @import("primitive/u320_pow10.zig");
    _ = @import("primitive/quot320_residue.zig");
    _ = @import("primitive/quot320_rem160.zig");
    _ = @import("primitive/u320_test.zig");
    _ = @import("core/d48_u320_bridge.zig");
    _ = @import("primitive/div_pow10_recipmul320.zig");
    _ = @import("primitive/u320_div_mg.zig");
    _ = @import("primitive/u320_isqrt.zig");
    _ = @import("core/d48_decide.zig");
    _ = @import("core/d48_bounds_test.zig");
    _ = @import("core/d48.zig");
    _ = @import("core/d48_finalize.zig");
    _ = @import("core/d48_compare.zig");
    _ = @import("core/d48_addsub.zig");
    _ = @import("core/d48_div.zig");
    _ = @import("core/u320_sqrt.zig");
    _ = @import("core/d48_sqrt.zig");
    _ = @import("core/d48_fma.zig");
    _ = @import("core/d48_round_to_integral.zig");
    _ = @import("core/d48_vectors_test.zig");
    _ = @import("core/d48_exp_constants.zig");
    _ = @import("core/d48_log_constants.zig");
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
    _ = @import("core/d128_min_max.zig");
    // Core wave J — §9 transcendental math
    _ = @import("core/d128_exp_constants.zig");
    _ = @import("core/d128_log_constants.zig");
    _ = @import("core/d128_log.zig");
    _ = @import("core/d128_exp.zig");
    _ = @import("core/d128_pown.zig");
    _ = @import("core/d128_pow.zig");
    _ = @import("core/d128_rootn.zig");
    _ = @import("core/d128_compound.zig");
    // Rosetta core conformance gate
    _ = @import("core/rosetta/dispatch.zig");
    _ = @import("core/rosetta/native_corpus.zig");
    _ = @import("core/rosetta/d48_gap_lines_test.zig");
    // Core BasicFinance (compositions of the core ops — Finance.md)
    _ = @import("core/basic_finance.zig");
    // Public wrapper (D-Z4) + WrapperRosetta conformance gate + Finance namespace
    _ = @import("wrapper/enums.zig");
    _ = @import("wrapper/decimal128.zig");
    _ = @import("wrapper/finance.zig");
    _ = @import("wrapper/rosetta/wrapper_gate.zig");
}
