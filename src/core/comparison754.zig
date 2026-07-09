//! Comparison754 — the Core's compare currency (the compare cores and the IEEE
//! 754 predicate family). The constant values ARE the tri-state boundary codes,
//! so the cores cross the wrapper/core boundary with the raw value — no mapping.

const verify = @import("../verify.zig").verify;

pub const Comparison754 = i64;

pub const CMP754_LT: Comparison754 = 0;
pub const CMP754_EQ: Comparison754 = 1;
pub const CMP754_GT: Comparison754 = 2;
pub const CMP754_UNORDERED: Comparison754 = 3;

/// Maps a signum (−1/0/1) to LT/EQ/GT (signum + 1). Never yields UNORDERED —
/// that is set explicitly on the NaN path.
pub inline fn comparison754_fromSignum(signum: i64) Comparison754 {
    verify((signum >= -1) and (signum <= 1), "");
    return signum + 1;
}
