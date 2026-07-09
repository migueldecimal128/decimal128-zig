//! decimal128 — native Zig port (9th implementation). Module root.
//!
//! Per D-Z1 the root re-exports only the public wrapper; the Primitive and Core
//! engines are imported internally but not surfaced here. The wrapper is added
//! in a later wave — for now the root only anchors the internal test graph.

const std = @import("std");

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
}
