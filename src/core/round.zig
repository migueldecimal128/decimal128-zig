//! The rounding-direction value (a wrapped Int code) and the branchless packed-
//! table rounding decisions: needsRoundUp (round/sticky → up?), the magnitude-
//! space direction remap, and the overflow/underflow collapse predicates. The
//! integer codes are load-bearing (they index the packed bit-tables); do not
//! reorder (§6.4). Round is a value struct (mirrors Swift/Rust).

const std = @import("std");
const Residue = @import("../primitive/residue.zig").Residue;
const verify = @import("../verify.zig").verify;

pub const Round = struct {
    code: i64,

    pub const ROUND_TIES_TO_EVEN = Round{ .code = 0 };
    pub const ROUND_TIES_TO_AWAY = Round{ .code = 1 };
    pub const ROUND_TOWARD_ZERO = Round{ .code = 2 };
    pub const ROUND_TOWARD_POSITIVE = Round{ .code = 3 };
    pub const ROUND_TOWARD_NEGATIVE = Round{ .code = 4 };

    pub inline fn from_code(code: i64) Round {
        return Round{ .code = code };
    }

    pub fn description(self: Round) []const u8 {
        if (self.code == 0) {
            return "tiesToEven";
        } else if (self.code == 1) {
            return "tiesToAway";
        } else if (self.code == 2) {
            return "towardZero";
        } else if (self.code == 3) {
            return "towardPositive";
        } else if (self.code == 4) {
            return "towardNegative";
        } else {
            return "<< INVALID Round >>";
        }
    }
};

const ULP_BIAS_MAP: i64 = 0b0_00000000_00001110_00000000_00001100_00001000;

/// Whether a truncated magnitude rounds up under this direction, given the
/// result sign, the parity of the retained low digit, and the discarded residue.
pub fn needsRoundUp(rounding: Round, sign: bool, isOdd: bool, residue: Residue) bool {
    return ulpBias(forMagnitude(rounding, sign), isOdd, residue) != 0;
}

inline fn ulpBias(roundingCode: Round, isOdd: bool, residue: Residue) i64 {
    verify((residue & ~@as(i64, 3)) == 0, "");
    const bias_map_even_odd = ULP_BIAS_MAP | (@as(i64, @intFromBool(isOdd)) << 2);
    const bit_index = (roundingCode.code << 3) + residue;
    // bias_map_even_odd is a non-negative packed bit table and bit_index < 64.
    const rounding_map_shifted = bias_map_even_odd >> @intCast(bit_index);
    return rounding_map_shifted & 1;
}

/// Maps a (signed-space) rounding direction to the equivalent direction for
/// operating on the unsigned magnitude. The two directional rules swap on a
/// negative sign; the three sign-symmetric rules are unchanged.
pub inline fn forMagnitude(roundingCode: Round, sign: bool) Round {
    const magnitude_map: i64 = 0x0003_4210_0004_3210;
    const index = (@as(i64, @intFromBool(sign)) << 3) | roundingCode.code;
    const shift = index << 2; // index * 4
    const result = (magnitude_map >> @intCast(shift)) & 0xF;
    return Round.from_code(result);
}

/// Whether overflow under this rounding direction produces infinity (vs. the
/// largest representable finite value).
pub fn roundingOverflowsToInfinity(rounding: Round, sign: bool) bool {
    const table: i64 = 0x21033;
    const sign_bit: i64 = @intFromBool(sign);
    const shift = (rounding.code << 2) + sign_bit;
    return ((table >> @intCast(shift)) & 1) != 0;
}

/// Whether underflow under this rounding direction collapses to zero (vs. the
/// smallest representable subnormal magnitude).
pub fn roundingUnderflowsToZero(rounding: Round, sign: bool) bool {
    const table: i64 = 0x12333;
    const sign_bit: i64 = @intFromBool(sign);
    const shift = (rounding.code << 2) + sign_bit;
    return ((table >> @intCast(shift)) & 1) != 0;
}

const R = @import("../primitive/residue.zig");
const expect = std.testing.expect;

test "ties-to-even rounds half up only on odd retained digit" {
    try expect(needsRoundUp(Round.ROUND_TIES_TO_EVEN, false, true, R.RESIDUE_HALF)); // odd → up
    try expect(!needsRoundUp(Round.ROUND_TIES_TO_EVEN, false, false, R.RESIDUE_HALF)); // even → stay
    try expect(needsRoundUp(Round.ROUND_TIES_TO_EVEN, false, false, R.RESIDUE_GT_HALF));
    try expect(!needsRoundUp(Round.ROUND_TIES_TO_EVEN, false, true, R.RESIDUE_LT_HALF));
}

test "directional rounding respects sign" {
    // toward-positive: positive magnitudes round up on any nonzero residue,
    // negative magnitudes truncate.
    try expect(needsRoundUp(Round.ROUND_TOWARD_POSITIVE, false, false, R.RESIDUE_LT_HALF));
    try expect(!needsRoundUp(Round.ROUND_TOWARD_POSITIVE, true, false, R.RESIDUE_LT_HALF));
    // toward-zero never rounds up.
    try expect(!needsRoundUp(Round.ROUND_TOWARD_ZERO, false, true, R.RESIDUE_GT_HALF));
    try expect(!needsRoundUp(Round.ROUND_TOWARD_ZERO, true, true, R.RESIDUE_GT_HALF));
}

test "overflow / underflow collapse predicates" {
    // ties-to-even overflows to infinity for both signs.
    try expect(roundingOverflowsToInfinity(Round.ROUND_TIES_TO_EVEN, false));
    try expect(roundingOverflowsToInfinity(Round.ROUND_TIES_TO_EVEN, true));
    // toward-zero overflows to the largest finite (never infinity).
    try expect(!roundingOverflowsToInfinity(Round.ROUND_TOWARD_ZERO, false));
    // toward-positive underflows a positive to the smallest subnormal, not zero.
    try expect(!roundingUnderflowsToZero(Round.ROUND_TOWARD_POSITIVE, false));
    try expect(roundingUnderflowsToZero(Round.ROUND_TOWARD_ZERO, false));
}

test "description" {
    try std.testing.expectEqualStrings("tiesToEven", Round.ROUND_TIES_TO_EVEN.description());
    try std.testing.expectEqualStrings("towardNegative", Round.ROUND_TOWARD_NEGATIVE.description());
}
