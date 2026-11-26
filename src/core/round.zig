//! The five IEEE 754 rounding directions, and the rounding decisions as branchless
//! packed-table lookups: needsRoundUp (round/sticky -> up?), the magnitude-space
//! direction remap (forMagnitude), and the overflow/underflow collapse predicates. The
//! direction codes are load-bearing: they index the packed bit-tables
//! (CrossPlatformArchitecture.md Section 6.4), so do not reorder.
//!
//! In Zig: a value struct wrapping an Int code.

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

/// Bias for the magnitude-mapped rounding direction: 1 if the truncated value
/// rounds up, 0 otherwise.
inline fn ulpBias(roundingCode: Round, isOdd: bool, residue: Residue) i64 {
    verify((residue & ~@as(i64, 3)) == 0, "");
    const bias_map_even_odd = ULP_BIAS_MAP | (@as(i64, @intFromBool(isOdd)) << 2);
    const bit_index = (roundingCode.code << 3) + residue;
    // bias_map_even_odd is a non-negative packed bit table and bit_index < 64.
    const rounding_map_shifted = bias_map_even_odd >> @intCast(bit_index);
    return rounding_map_shifted & 1;
}

/// Returns the rounding-direction code to apply when operating on the
/// magnitude of a signed value with this rounding direction.
///
/// For sign-magnitude representations, arithmetic is performed on the
/// unsigned magnitude with the sign reattached at the end. This requires
/// mapping the original (signed-space) rounding direction to an equivalent
/// direction in magnitude space:
///
/// | Direction          | Positive sign | Negative sign     |
/// |--------------------|---------------|-------------------|
/// | `tiesToEven`       | unchanged     | unchanged         |
/// | `tiesToAway`       | unchanged     | unchanged         |
/// | `towardZero`       | unchanged     | unchanged         |
/// | `towardPositive`   | unchanged     | `towardNegative`  |
/// | `towardNegative`   | unchanged     | `towardPositive`  |
///
/// Rounding toward +inf on a negative value moves toward zero in magnitude
/// space -- equivalent to rounding toward -inf on the magnitude. The two
/// directional rules swap; the three sign-symmetric rules are unchanged.
///
/// Operates on raw codes (in and out): the result immediately indexes the
/// ulp-bias table in `ulpBias`, so composing in `Int` space avoids an
/// enum round-trip in the hot path.
///
/// ## Encoding
///
/// Branchless via a packed lookup. The map holds 4-bit nybbles indexed by
/// `(sign ? 8 : 0) | code`:
///
///   Positive sign (indices 0..4):  identity map (low 32 bits)
///   Negative sign (indices 8..12): swap of 3 and 4 (high 32 bits)
///
/// - Parameter sign: `true` if the operand is negative, `false` if positive.
pub inline fn forMagnitude(roundingCode: Round, sign: bool) Round {
    const magnitude_map: i64 = 0x0003_4210_0004_3210;
    const index = (if (sign) @as(i64, 8) else 0) | roundingCode.code;
    const shift = index << 2; // index * 4
    const result = (magnitude_map >> @intCast(shift)) & 0xF;
    return Round.from_code(result);
}

/// Whether overflow under this rounding direction produces infinity
/// (vs. the largest representable finite value).
///
/// | Rounding direction | Result    |
/// |--------------------|-----------|
/// | `tiesToEven`       | `true`    |
/// | `tiesToAway`       | `true`    |
/// | `towardZero`       | `false`   |
/// | `towardPositive`   | `!sign`   |
/// | `towardNegative`   | `sign`    |
///
/// ## Encoding
///
/// Branchless via a packed lookup. Each rounding mode is assigned a 4-bit
/// nybble; within a nybble:
///
///     bit 0 = answer when sign = false
///     bit 1 = answer when sign = true
///     bits 2, 3 = unused (zero)
///
/// Per-mode nybble values:
///
/// | Mode (code)          | sign=false | sign=true | nybble |
/// |----------------------|------------|-----------|--------|
/// | `tiesToEven`     (0) | 1          | 1         | `0x3`  |
/// | `tiesToAway`     (1) | 1          | 1         | `0x3`  |
/// | `towardZero`     (2) | 0          | 0         | `0x0`  |
/// | `towardPositive` (3) | 1          | 0         | `0x1`  |
/// | `towardNegative` (4) | 0          | 1         | `0x2`  |
///
/// Nybbles are packed with code 0 in the lowest nybble:
///
///     code:     4     3     2     1     0
///     nybble:  0x2   0x1   0x0   0x3   0x3
///     table = 0x21033
///
/// Lookup is `(table >> (code * 4 + signBit)) & 1`.
pub fn roundingOverflowsToInfinity(rounding: Round, sign: bool) bool {
    const table: i64 = 0x21033;
    const sign_bit: i64 = @intFromBool(sign);
    const shift = (rounding.code << 2) + sign_bit;
    return ((table >> @intCast(shift)) & 1) != 0;
}

/// Whether underflow under this rounding direction collapses to zero
/// (vs. the smallest representable subnormal magnitude).
///
/// | Rounding direction | Result    |
/// |--------------------|-----------|
/// | `tiesToEven`       | `true`    |
/// | `tiesToAway`       | `true`    |
/// | `towardZero`       | `true`    |
/// | `towardPositive`   | `sign`    |
/// | `towardNegative`   | `!sign`   |
///
/// ## Encoding
///
/// Branchless via a packed lookup. Each rounding mode is assigned a 4-bit
/// nybble; within a nybble:
///
///     bit 0 = answer when sign = false
///     bit 1 = answer when sign = true
///     bits 2, 3 = unused (zero)
///
/// Per-mode nybble values:
///
/// | Mode (code)          | sign=false | sign=true | nybble |
/// |----------------------|------------|-----------|--------|
/// | `tiesToEven`     (0) | 1          | 1         | `0x3`  |
/// | `tiesToAway`     (1) | 1          | 1         | `0x3`  |
/// | `towardZero`     (2) | 1          | 1         | `0x3`  |
/// | `towardPositive` (3) | 0          | 1         | `0x2`  |
/// | `towardNegative` (4) | 1          | 0         | `0x1`  |
///
/// Nybbles are packed with code 0 in the lowest nybble:
///
///     code:     4     3     2     1     0
///     nybble:  0x1   0x2   0x3   0x3   0x3
///     table = 0x12333
///
/// Lookup is `(table >> (code * 4 + signBit)) & 1`.
pub fn roundingUnderflowsToZero(rounding: Round, sign: bool) bool {
    const table: i64 = 0x12333;
    const sign_bit: i64 = @intFromBool(sign);
    const shift = (rounding.code << 2) + sign_bit;
    return ((table >> @intCast(shift)) & 1) != 0;
}

const R = @import("../primitive/residue.zig");
