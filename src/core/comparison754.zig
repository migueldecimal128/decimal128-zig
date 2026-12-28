// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Comparison754 is the Core's compare currency (used by the compare cores and the IEEE
//! 754 predicate family). Its values ARE the tri-state boundary codes (LT = 0, EQ = 1,
//! GT = 2, UNORDERED = 3), so the cores cross the wrapper/core boundary with the raw
//! value -- no mapping table, no conversion. The CMP754_* constants are the single point
//! that names those codes for callers of the `d128_cmp754Quiet*` Int API, so the two
//! can never drift.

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
