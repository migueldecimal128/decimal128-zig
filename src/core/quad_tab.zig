//! QUAD_TAB[n] is the four ASCII characters of n < 10^4 with leading zeros, the
//! thousands in the low byte, 40 KB, built at compile time. Two entries make the
//! eight-digit lane of d128_print.zig.

pub const QUAD_TAB: [10000]u32 = blk: {
    @setEvalBranchQuota(100000);
    var t: [10000]u32 = undefined;
    for (&t, 0..) |*e, n| {
        const d0: u32 = n / 1000;
        const d1: u32 = n / 100 % 10;
        const d2: u32 = n / 10 % 10;
        const d3: u32 = n % 10;
        e.* = (0x30 + d0) | ((0x30 + d1) << 8) | ((0x30 + d2) << 16) | ((0x30 + d3) << 24);
    }
    break :blk t;
};

/// The four ASCII digits of n < 10^4, the first in the low byte.
pub inline fn quadTab(n: u64) u32 {
    return QUAD_TAB[@intCast(n)];
}
