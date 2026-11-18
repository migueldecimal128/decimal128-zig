//! The public, language-idiomatic face of the library (D-Z4). `Decimal128` wraps
//! the package-internal `core.D128` engine and adapts it to Zig conventions:
//! methods (Zig has no operator overloading — WrapperLayer.md §11 / D-Z4), a
//! caller-owned `DecimalContext` flag sink, optional-returning parsing, and
//! idiomatic value enums for rounding and formatting.
//!
//! The bare methods (`add`, `squareRoot`, …) round ties-to-even with no flag
//! tracking, the way `f64` arithmetic does. For an explicit rounding direction
//! use the `Rounding` receiver methods; for IEEE 754 exception flags use the
//! `DecimalContext` receiver methods (modifier-as-receiver, WrapperLayer.md §11).
//!
//! `Rounding` and `DecimalContext` live here alongside `Decimal128` because the
//! three are mutually referential and Zig binds a type's methods in one block.

const std = @import("std");

const core = @import("core.zig");
const D128 = core.D128;
const Round = core.Round;
const Flags = core.Flags;
const Context = core.Context;

const enums = @import("enums.zig");
pub const DecimalComparison = enums.DecimalComparison;
pub const DecimalStyle = enums.DecimalStyle;
pub const DecimalFlags = enums.DecimalFlags;
pub const DecimalClass = enums.DecimalClass;

// MARK: - Rounding

/// A rounding direction for inexact results, per IEEE 754-2019. The idiomatic
/// camelCase face of the core's load-bearing `Round` codes; the values mirror
/// the core ordering exactly.
pub const Rounding = enum(i64) {
    tiesToEven = 0,
    tiesToAway = 1,
    towardZero = 2,
    towardPositive = 3,
    towardNegative = 4,

    /// Bridge to the package-internal `Round` value.
    pub inline fn coreRound(self: Rounding) Round {
        return Round.from_code(@intFromEnum(self));
    }

    /// Bridge from a package-internal `Round` value.
    pub inline fn fromCore(r: Round) Rounding {
        return @enumFromInt(r.code);
    }

    // Arithmetic on the rounding direction (modifier-as-receiver): the direction
    // is the receiver, the operands are parameters. Each rounds in `self`'s
    // direction and raises no flags — the no-flag counterpart of the
    // `DecimalContext` arithmetic. WrapperLayer.md §11.

    /// `a + b`, rounded in this direction.
    pub fn add(self: Rounding, a: Decimal128, b: Decimal128) Decimal128 {
        return .{ .core = core.d128_add_rnd(a.core, b.core, self.coreRound()) };
    }
    /// `a - b`, rounded in this direction.
    pub fn subtract(self: Rounding, a: Decimal128, b: Decimal128) Decimal128 {
        return .{ .core = core.d128_subtract_rnd(a.core, b.core, self.coreRound()) };
    }
    /// `a * b`, rounded in this direction.
    pub fn multiply(self: Rounding, a: Decimal128, b: Decimal128) Decimal128 {
        return .{ .core = core.d128_multiply_rnd(a.core, b.core, self.coreRound()) };
    }
    /// `a / b`, rounded in this direction.
    pub fn divide(self: Rounding, a: Decimal128, b: Decimal128) Decimal128 {
        return .{ .core = core.d128_divide_rnd(a.core, b.core, self.coreRound()) };
    }

    /// `x` rounded to an integral (no fractional digits) in this direction.
    /// Quiet — raises no flags.
    pub fn roundToIntegral(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_roundToIntegral_rnd(x.core, self.coreRound()) };
    }

    /// `x` re-expressed to share `other`'s quantum (IEEE `quantize`), rounding
    /// the coefficient in this direction. Quiet — raises no flags.
    pub fn quantized(self: Rounding, x: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_quantize_rnd(x.core, other.core, self.coreRound()) };
    }

    /// Converts `x` to `i64`, discarding any fraction in this direction, no flag
    /// tracking. A NaN/infinite/out-of-range operand returns an unspecified
    /// sentinel.
    pub fn toInt64(self: Rounding, x: Decimal128) i64 {
        return switch (self) {
            .tiesToEven => core.d128_toInt64TiesToEven_ctxnull(x.core, null),
            .tiesToAway => core.d128_toInt64TiesToAway_ctxnull(x.core, null),
            .towardZero => core.d128_toInt64TowardZero_ctxnull(x.core, null),
            .towardPositive => core.d128_toInt64TowardPositive_ctxnull(x.core, null),
            .towardNegative => core.d128_toInt64TowardNegative_ctxnull(x.core, null),
        };
    }

    /// Like `toInt64`, but the signaling form (IEEE convertToIntegerExact).
    /// Without a context there is no sink, so the `inexact` signal is dropped.
    pub fn toInt64SignalingInexact(self: Rounding, x: Decimal128) i64 {
        return switch (self) {
            .tiesToEven => core.d128_toInt64TiesToEvenSignalInexact_ctxnull(x.core, null),
            .tiesToAway => core.d128_toInt64TiesToAwaySignalInexact_ctxnull(x.core, null),
            .towardZero => core.d128_toInt64TowardZeroSignalInexact_ctxnull(x.core, null),
            .towardPositive => core.d128_toInt64TowardPositiveSignalInexact_ctxnull(x.core, null),
            .towardNegative => core.d128_toInt64TowardNegativeSignalInexact_ctxnull(x.core, null),
        };
    }

    /// Converts `x` to `u64`, discarding any fraction in this direction, no flag
    /// tracking. A NaN/infinite/negative/out-of-range operand returns 0.
    pub fn toUInt64(self: Rounding, x: Decimal128) u64 {
        return switch (self) {
            .tiesToEven => core.d128_toUInt64TiesToEven_ctxnull(x.core, null),
            .tiesToAway => core.d128_toUInt64TiesToAway_ctxnull(x.core, null),
            .towardZero => core.d128_toUInt64TowardZero_ctxnull(x.core, null),
            .towardPositive => core.d128_toUInt64TowardPositive_ctxnull(x.core, null),
            .towardNegative => core.d128_toUInt64TowardNegative_ctxnull(x.core, null),
        };
    }

    /// Like `toUInt64`, but the signaling form (IEEE convertToIntegerExact).
    /// Without a context there is no sink, so the `inexact` signal is dropped.
    pub fn toUInt64SignalingInexact(self: Rounding, x: Decimal128) u64 {
        return switch (self) {
            .tiesToEven => core.d128_toUInt64TiesToEvenSignalInexact_ctxnull(x.core, null),
            .tiesToAway => core.d128_toUInt64TiesToAwaySignalInexact_ctxnull(x.core, null),
            .towardZero => core.d128_toUInt64TowardZeroSignalInexact_ctxnull(x.core, null),
            .towardPositive => core.d128_toUInt64TowardPositiveSignalInexact_ctxnull(x.core, null),
            .towardNegative => core.d128_toUInt64TowardNegativeSignalInexact_ctxnull(x.core, null),
        };
    }

    // Math family on the rounding direction (flag-free): the direction is the
    // receiver, the operand(s) are parameters, and no flags are raised — the
    // no-flag counterpart of the `DecimalContext` math. WrapperLayer.md §11.

    /// The square root of `x`, rounded in this direction.
    pub fn squareRoot(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_sqrt_rnd(x.core, self.coreRound()) };
    }
    /// `a × b + c` (fused multiply-add) with a single rounding in this direction.
    pub fn fma(self: Rounding, a: Decimal128, b: Decimal128, c: Decimal128) Decimal128 {
        return .{ .core = core.d128_fma_rnd(a.core, b.core, c.core, self.coreRound()) };
    }
    /// `x²` (`x × x`), rounded in this direction.
    pub fn square(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_square_rnd(x.core, self.coreRound()) };
    }
    /// `eˣ`, rounded in this direction.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn exp(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp_rnd(x.core, self.coreRound()) };
    }
    /// `10ˣ`, rounded in this direction.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn exp10(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp10_rnd(x.core, self.coreRound()) };
    }
    /// `ln x`, rounded in this direction.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn ln(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_ln_rnd(x.core, self.coreRound()) };
    }
    /// `log₁₀ x`, rounded in this direction.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn log10(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_log10_rnd(x.core, self.coreRound()) };
    }
    /// `ln(1 + x)`, rounded in this direction.
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn lnp1(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_lnp1_rnd(x.core, self.coreRound()) };
    }
    /// `log₂(1 + x)`, rounded in this direction.
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn log2p1(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_log2p1_rnd(x.core, self.coreRound()) };
    }
    /// `log₁₀(1 + x)`, rounded in this direction.
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn log10p1(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_log10p1_rnd(x.core, self.coreRound()) };
    }
    /// `eˣ − 1`, rounded in this direction.
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn expm1(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_expm1_rnd(x.core, self.coreRound()) };
    }
    /// `10ˣ − 1`, rounded in this direction.
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn exp10m1(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp10m1_rnd(x.core, self.coreRound()) };
    }
    /// `xⁿ` for an integer power `n` (IEEE `pown`), rounded in this direction.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn raisedToInt(self: Rounding, x: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_pown_rnd(x.core, n, self.coreRound()) };
    }
    /// `xˣ` for a decimal power (IEEE `pow`), rounded in this direction.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn raisedTo(self: Rounding, x: Decimal128, exponent: Decimal128) Decimal128 {
        return .{ .core = core.d128_pow_rnd(x.core, exponent.core, self.coreRound()) };
    }
    /// The `n`th root of `x` (IEEE `rootn`), rounded in this direction.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn root(self: Rounding, x: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_rootn_rnd(x.core, n, self.coreRound()) };
    }
    /// `(1 + x)ⁿ` (IEEE `compound`), rounded in this direction.
    pub fn compounded(self: Rounding, x: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_compound_rnd(x.core, n, self.coreRound()) };
    }
};

// MARK: - Decimal128

/// An IEEE 754-2019 decimal128 floating-point value.
pub const Decimal128 = struct {
    /// The package-internal engine value. Not surfaced: the whole point of the
    /// wrapper is that callers never see `D128` or the `d128_*` boundary.
    core: D128,

    // MARK: - Well-known values

    /// A quiet NaN with no payload.
    pub const nan = Decimal128{ .core = core.D128_QNAN0 };
    /// A signaling NaN with no payload.
    pub const signalingNaN = Decimal128{ .core = core.D128_SNAN0 };
    /// Positive infinity.
    pub const infinity = Decimal128{ .core = core.D128_POS_INFINITY };
    /// Positive zero with a quantum exponent of 0.
    pub const zero = Decimal128{ .core = core.D128_ZERO };

    // MARK: - Construction

    /// A value exactly equal to the given integer.
    pub inline fn fromInt(value: i64) Decimal128 {
        return .{ .core = core.d128_fromInt64(value) };
    }

    /// A value exactly equal to the given unsigned integer.
    pub inline fn fromUInt(value: u64) Decimal128 {
        return .{ .core = core.d128_fromUInt64(value) };
    }

    /// Parses a decimal string (e.g. `"3.14"`, `"-1E+10"`, `"Infinity"`,
    /// `"NaN"`). Returns `null` if the text is not a valid decimal128 string.
    pub fn parse(text: []const u8) ?Decimal128 {
        var out: D128 = undefined;
        if (core.d128_parse(text, &out)) return .{ .core = out };
        return null;
    }

    /// Parses a decimal string, returning a quiet NaN instead of `null` when the
    /// text is invalid. Rounds ties-to-even and raises no flags. For IEEE/GDAS
    /// parse semantics (rounding + flags) use `DecimalContext.parseOrNaN`.
    pub fn parseOrNaN(text: []const u8) Decimal128 {
        return .{ .core = core.d128_parseOrNaN(text) };
    }

    /// A value with the magnitude of `magnitudeOf` and the sign of `signOf`
    /// (IEEE `copySign`).
    pub fn fromSignMagnitude(signOf: Decimal128, magnitudeOf: Decimal128) Decimal128 {
        return .{ .core = core.d128_copySign(magnitudeOf.core, signOf.core) };
    }

    // MARK: - Classification

    /// `true` if this value is a quiet or signaling NaN.
    pub inline fn isNaN(self: Decimal128) bool {
        return core.d128_isNAN(self.core);
    }
    /// `true` if this value is a signaling NaN.
    pub inline fn isSignalingNaN(self: Decimal128) bool {
        return core.d128_isSNAN(self.core);
    }
    /// `true` if this value is finite (neither infinite nor NaN).
    pub inline fn isFinite(self: Decimal128) bool {
        return core.d128_isFinite(self.core);
    }
    /// `true` if this value is positive or negative infinity.
    pub inline fn isInfinite(self: Decimal128) bool {
        return core.d128_isINF(self.core);
    }
    /// `true` if this value is positive or negative zero.
    pub inline fn isZero(self: Decimal128) bool {
        return core.d128_isZER(self.core);
    }
    /// `true` if this value is finite, nonzero, and not subnormal.
    pub inline fn isNormal(self: Decimal128) bool {
        return core.d128_isNormal(self.core);
    }
    /// `true` if this value is finite, nonzero, and below the normal range.
    pub inline fn isSubnormal(self: Decimal128) bool {
        return core.d128_isSubnormal(self.core);
    }
    /// `true` if this value is in canonical encoding (always `true` here).
    pub inline fn isCanonical(self: Decimal128) bool {
        return core.d128_isCanonical(self.core);
    }
    /// `true` if the sign bit is set (negative, including `-0` and `-NaN`).
    pub inline fn isSignNegative(self: Decimal128) bool {
        return core.d128_isNegative(self.core);
    }
    /// `true` if the sign bit is clear.
    pub inline fn isSignPositive(self: Decimal128) bool {
        return !core.d128_isNegative(self.core);
    }
    /// The IEEE 754 class of this value.
    pub inline fn decimalClass(self: Decimal128) DecimalClass {
        return @enumFromInt(core.d128_ieeeClass(self.core));
    }

    // MARK: - Bare arithmetic (ties-to-even, quiet — no flags)

    /// `self + other`, rounded ties-to-even.
    pub fn add(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_add_tte(self.core, other.core) };
    }
    /// `self - other`, rounded ties-to-even.
    pub fn subtract(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_subtract_tte(self.core, other.core) };
    }
    /// `self * other`, rounded ties-to-even.
    pub fn multiply(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_multiply_tte(self.core, other.core) };
    }
    /// `self / other`, rounded ties-to-even.
    pub fn divide(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_divide_tte(self.core, other.core) };
    }

    /// The magnitude (absolute value).
    pub fn magnitude(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_abs(self.core) };
    }
    /// The additive inverse (`-self`).
    pub fn negated(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_negate(self.core) };
    }

    // MARK: - Bare math (ties-to-even, quiet)

    /// The square root, rounded ties-to-even.
    pub fn squareRoot(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_sqrt_tte(self.core) };
    }
    /// `self²` (`self × self`), rounded ties-to-even.
    pub fn square(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_square_tte(self.core) };
    }
    /// `self + (lhs × rhs)` computed with a single rounding (ties-to-even).
    pub fn addingProduct(self: Decimal128, lhs: Decimal128, rhs: Decimal128) Decimal128 {
        return .{ .core = core.d128_fma_tte(lhs.core, rhs.core, self.core) };
    }
    /// `eˣ`, rounded ties-to-even.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn exp(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp_tte(self.core) };
    }
    /// `10ˣ`, rounded ties-to-even.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn exp10(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp10_tte(self.core) };
    }
    /// `ln x`, rounded ties-to-even.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn ln(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_ln_tte(self.core) };
    }
    /// `log₁₀ x`, rounded ties-to-even.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn log10(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_log10_tte(self.core) };
    }
    /// `ln(1 + self)`, rounded ties-to-even (IEEE `logp1`).
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn lnp1(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_lnp1_tte(self.core) };
    }
    /// `log₂(1 + self)`, rounded ties-to-even (IEEE `log2p1`).
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn log2p1(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_log2p1_tte(self.core) };
    }
    /// `log₁₀(1 + self)`, rounded ties-to-even (IEEE `log10p1`).
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn log10p1(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_log10p1_tte(self.core) };
    }
    /// `eˣ − 1`, rounded ties-to-even (IEEE `expm1`).
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn expm1(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_expm1_tte(self.core) };
    }
    /// `10ˣ − 1`, rounded ties-to-even (IEEE `exp10m1`).
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn exp10m1(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp10m1_tte(self.core) };
    }
    /// `selfⁿ` for an integer power `n` (IEEE `pown`), rounded ties-to-even.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn raisedToInt(self: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_pown_tte(self.core, n) };
    }
    /// `selfˣ` for a decimal power (IEEE `pow`), rounded ties-to-even.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn raisedTo(self: Decimal128, exponent: Decimal128) Decimal128 {
        return .{ .core = core.d128_pow_tte(self.core, exponent.core) };
    }
    /// The `n`th root (IEEE `rootn`), rounded ties-to-even.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn root(self: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_rootn_tte(self.core, n) };
    }
    /// `(1 + self)ⁿ` (IEEE `compound`), rounded ties-to-even.
    pub fn compounded(self: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_compound_tte(self.core, n) };
    }
    /// The truncating remainder of `self / other` (fmod / C `%` semantics).
    pub fn remainderTrunc(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_remainderTrunc(self.core, other.core) };
    }
    /// The IEEE 754 near remainder of `self / other`.
    pub fn remainderNear(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_remainderNear(self.core, other.core) };
    }
    /// The integer part of `self / other`, truncated toward zero (IEEE
    /// `divideInteger`), rounded ties-to-even.
    pub fn integerDivided(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_divideInteger(self.core, other.core) };
    }
    /// The adjusted (scientific) exponent as a `Decimal128` (IEEE `logB`).
    pub fn logB(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_logB_ctxnull(self.core, null) };
    }

    // MARK: - Rounding / quantum (bare)

    /// This value rounded to an integral (no fractional digits), ties-to-even,
    /// quiet — raises no flags.
    pub fn rounded(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_roundToIntegral_rnd(self.core, Round.ROUND_TIES_TO_EVEN) };
    }
    /// The least representable value greater than this one (IEEE `nextUp`).
    pub fn nextUp(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_nextUp_ctxnull(self.core, null) };
    }
    /// The greatest representable value less than this one (IEEE `nextDown`).
    pub fn nextDown(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_nextDown_ctxnull(self.core, null) };
    }
    /// This value multiplied by `10ⁿ` by adjusting the exponent (IEEE `scaleB`).
    pub fn scaled(self: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_scaleB_ctxnull(self.core, n, null) };
    }
    /// This value re-expressed to share `other`'s quantum (IEEE `quantize`),
    /// rounding ties-to-even.
    pub fn quantized(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_quantize_tte(self.core, other.core) };
    }
    /// Whether this value and `other` already share the same quantum.
    pub fn hasSameQuantum(self: Decimal128, other: Decimal128) bool {
        return core.d128_isSameQuantum(self.core, other.core);
    }
    /// This value's quantum exponent `q` (its quantum is `1 × 10^q`), no flags.
    pub fn quantumExponent(self: Decimal128) i64 {
        return core.d128_quantumInt_ctxnull(self.core, null);
    }
    /// This value with trailing decimal zeros stripped (IEEE `stripTrailingZeros`).
    pub fn strippingTrailingZeros(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_stripTrailingZeros(self.core, 99) };
    }

    // MARK: - Ordering / comparison

    /// The lesser of `x` and `y`; NaN if either is NaN (IEEE `minimum`).
    pub fn minimum(x: Decimal128, y: Decimal128) Decimal128 {
        return .{ .core = core.d128_minimum(x.core, y.core) };
    }
    /// The greater of `x` and `y`; NaN if either is NaN (IEEE `maximum`).
    pub fn maximum(x: Decimal128, y: Decimal128) Decimal128 {
        return .{ .core = core.d128_maximum(x.core, y.core) };
    }
    /// The lesser-magnitude operand; NaN if either is NaN.
    pub fn minimumMagnitude(x: Decimal128, y: Decimal128) Decimal128 {
        return .{ .core = core.d128_minimumMagnitude(x.core, y.core) };
    }
    /// The greater-magnitude operand; NaN if either is NaN.
    pub fn maximumMagnitude(x: Decimal128, y: Decimal128) Decimal128 {
        return .{ .core = core.d128_maximumMagnitude(x.core, y.core) };
    }
    /// The lesser of `x` and `y`, ignoring a single NaN operand (IEEE `minimumNumber`).
    pub fn minimumNumber(x: Decimal128, y: Decimal128) Decimal128 {
        return .{ .core = core.d128_minimumNumber(x.core, y.core) };
    }
    /// The greater of `x` and `y`, ignoring a single NaN operand.
    pub fn maximumNumber(x: Decimal128, y: Decimal128) Decimal128 {
        return .{ .core = core.d128_maximumNumber(x.core, y.core) };
    }
    /// The lesser-magnitude operand, ignoring a single NaN operand.
    pub fn minimumMagnitudeNumber(x: Decimal128, y: Decimal128) Decimal128 {
        return .{ .core = core.d128_minimumMagnitudeNumber(x.core, y.core) };
    }
    /// The greater-magnitude operand, ignoring a single NaN operand.
    pub fn maximumMagnitudeNumber(x: Decimal128, y: Decimal128) Decimal128 {
        return .{ .core = core.d128_maximumMagnitudeNumber(x.core, y.core) };
    }

    /// The quiet IEEE 754 partial comparison of `self` to `other`. NaN operands
    /// yield `.unordered`; a signaling-NaN operand additionally raises
    /// `invalidOperation` — use `DecimalContext.comparePartial` to capture it.
    pub fn comparePartial(self: Decimal128, other: Decimal128) DecimalComparison {
        return DecimalComparison.fromCode(core.d128_comparePartial(self.core, other.core));
    }
    /// IEEE 754 equality (`+0 == -0`, NaN compares unequal).
    pub fn isEqual(self: Decimal128, other: Decimal128) bool {
        return core.d128_isEqual(self.core, other.core);
    }
    /// `self < other` under IEEE rules (false if either is NaN).
    pub fn isLess(self: Decimal128, other: Decimal128) bool {
        return core.d128_isLess(self.core, other.core);
    }
    /// `self <= other` under IEEE rules (false if either is NaN).
    pub fn isLessThanOrEqual(self: Decimal128, other: Decimal128) bool {
        return core.d128_isLessEqual(self.core, other.core);
    }
    /// `true` if either operand is NaN (so the two are not ordered).
    pub fn isUnordered(self: Decimal128, other: Decimal128) bool {
        return core.d128_isUnordered(self.core, other.core);
    }
    /// IEEE 754 inequality (NaN compares unequal, so this is `true` for NaN).
    pub fn isNotEqual(self: Decimal128, other: Decimal128) bool {
        return core.d128_isNotEqual(self.core, other.core);
    }
    /// `self > other` under IEEE rules (false if either is NaN).
    pub fn isGreater(self: Decimal128, other: Decimal128) bool {
        return core.d128_isGreater(self.core, other.core);
    }
    /// `self >= other` under IEEE rules (false if either is NaN).
    pub fn isGreaterThanOrEqual(self: Decimal128, other: Decimal128) bool {
        return core.d128_isGreaterEqual(self.core, other.core);
    }
    /// `true` if neither operand is NaN.
    pub fn isOrdered(self: Decimal128, other: Decimal128) bool {
        return core.d128_isOrdered(self.core, other.core);
    }
    /// NOT(`self > other`): `true` when `<=` or unordered.
    pub fn isNotGreater(self: Decimal128, other: Decimal128) bool {
        return core.d128_isNotGreater(self.core, other.core);
    }
    /// NOT(`self < other`): `true` when `>=` or unordered.
    pub fn isNotLess(self: Decimal128, other: Decimal128) bool {
        return core.d128_isNotLess(self.core, other.core);
    }
    /// `self > other` or unordered.
    pub fn isGreaterUnordered(self: Decimal128, other: Decimal128) bool {
        return core.d128_isGreaterUnordered(self.core, other.core);
    }
    /// `self < other` or unordered.
    pub fn isLessUnordered(self: Decimal128, other: Decimal128) bool {
        return core.d128_isLessUnordered(self.core, other.core);
    }

    // MARK: - Total order (never unordered)

    /// The IEEE 754 total-ordering predicate: a reflexive ordering over *all*
    /// values including NaNs, signed zeros, and cohort members.
    pub fn isTotallyOrdered(self: Decimal128, other: Decimal128) bool {
        return core.d128_isTotallyOrdered(self.core, other.core);
    }
    /// The magnitude form of `isTotallyOrdered` (signs ignored).
    pub fn isTotallyOrderedByMagnitude(self: Decimal128, other: Decimal128) bool {
        return core.d128_isTotallyOrderedMag(self.core, other.core);
    }
    /// The three-way total-ordering comparison. Never `.unordered`.
    pub fn totalOrdering(self: Decimal128, other: Decimal128) DecimalComparison {
        return totalThreeWay(self.isTotallyOrdered(other), other.isTotallyOrdered(self));
    }
    /// Total ordering of magnitudes (signs ignored). Never `.unordered`.
    pub fn totalMagnitudeOrdering(self: Decimal128, other: Decimal128) DecimalComparison {
        return totalThreeWay(
            self.isTotallyOrderedByMagnitude(other),
            other.isTotallyOrderedByMagnitude(self),
        );
    }

    // MARK: - Integer conversion (fallible-exact)

    /// `true` iff finite and within `i64` range under any rounding direction.
    pub fn fitsInt64(self: Decimal128) bool {
        return core.d128_fitsInt64(self.core);
    }
    /// `true` iff finite, non-negative in value, and within `u64` range.
    pub fn fitsUInt64(self: Decimal128) bool {
        return core.d128_fitsUInt64(self.core);
    }
    /// The exact `i64` value only when this is an exact integer in range, else
    /// `null` (no truncation or clamping). For rounding, use a `Rounding`/
    /// `DecimalContext` form.
    pub fn toInt64Exactly(self: Decimal128) ?i64 {
        if (!core.d128_isEqual(self.core, core.d128_roundToIntegralTowardZero(self.core))) return null;
        if (!core.d128_fitsInt64(self.core)) return null;
        return core.d128_toInt64TowardZero_ctxnull(self.core, null);
    }
    /// The exact `u64` value only when this is an exact integer in range, else
    /// `null`. `-0` converts to `0`.
    pub fn toUInt64Exactly(self: Decimal128) ?u64 {
        if (!core.d128_isEqual(self.core, core.d128_roundToIntegralTowardZero(self.core))) return null;
        if (!core.d128_fitsUInt64(self.core)) return null;
        return core.d128_toUInt64TowardZero_ctxnull(self.core, null);
    }

    // MARK: - Interchange encodings (BID / DPD)

    /// Decodes a value from its BID128 interchange encoding.
    pub fn fromBid128(pattern: u128) Decimal128 {
        return .{ .core = core.d128_from_bid128(.{ .v = pattern }) };
    }
    /// This value's BID128 interchange encoding.
    pub fn toBid128(self: Decimal128) u128 {
        return core.d128_to_bid128(self.core).v;
    }
    /// Decodes a value from its DPD128 interchange encoding.
    pub fn fromDpd128(pattern: u128) Decimal128 {
        return .{ .core = core.d128_from_dpd128(.{ .v = pattern }) };
    }
    /// This value's DPD128 interchange encoding.
    pub fn toDpd128(self: Decimal128) u128 {
        return core.d128_to_dpd128(self.core).v;
    }
    /// Decodes a value from its BID64 (decimal64) encoding — exact, never rounds.
    pub fn fromBid64(pattern: i64) Decimal128 {
        return .{ .core = core.d128_from_bid64(pattern) };
    }
    /// Decodes a value from its DPD64 (decimal64) encoding — exact, never rounds.
    pub fn fromDpd64(pattern: i64) Decimal128 {
        return .{ .core = core.d128_from_dpd64(pattern) };
    }

    // MARK: - Formatting

    /// Renders this value in the given style into `buf`, returning the written
    /// slice (a sub-slice of `buf`). `buf` should be >= 64 bytes. No allocation.
    pub fn string(self: Decimal128, style: DecimalStyle, buf: []u8) []const u8 {
        const n = core.d128_format(self.core, style.code(), buf);
        return buf[0..@intCast(n)];
    }
};

/// Collapse the two directions of a total-order `≤` test to a three-way result.
fn totalThreeWay(leftBelowEqual: bool, rightBelowEqual: bool) DecimalComparison {
    if (leftBelowEqual and rightBelowEqual) return .equal;
    return if (leftBelowEqual) .ascending else .descending;
}

// MARK: - DecimalContext

/// An IEEE 754 arithmetic context: a rounding direction plus an accumulating
/// sink of raised exception flags.
///
/// Pass a context (by pointer) to the receiver-method operation family to (a)
/// round by the context's `rounding` and (b) record any IEEE exceptions.
/// Flags accumulate across operations until `clearFlags()`. A `DecimalContext`
/// owns its flag sink; every operation rebuilds a core `Context` referring to
/// that owned sink, so the context is safe to move before first use.
pub const DecimalContext = struct {
    rounding: Rounding,
    flags: Flags,

    /// Creates a context with the given rounding and an empty flag sink.
    pub fn init(rounding: Rounding) DecimalContext {
        return .{ .rounding = rounding, .flags = Flags.new() };
    }

    /// The default IEEE 754 context: ties-to-even, empty sink.
    pub fn ieee754() DecimalContext {
        return DecimalContext.init(.tiesToEven);
    }

    inline fn coreCtx(self: *DecimalContext) Context {
        return Context.make(self.rounding.coreRound(), &self.flags);
    }

    /// Changes the rounding direction, keeping accumulated flags.
    pub fn setRounding(self: *DecimalContext, r: Rounding) void {
        self.rounding = r;
    }

    /// A snapshot of the exception flags raised so far through this context.
    pub fn raisedFlags(self: *const DecimalContext) DecimalFlags {
        return .{ .rawValue = self.flags.raw() };
    }

    /// Resets the accumulated flags to empty, keeping the rounding direction.
    pub fn clearFlags(self: *DecimalContext) void {
        self.flags = Flags.new();
    }

    /// Canonical `xuozi`-ordered letter rendering of the raised flags into `out`
    /// (>= 5 bytes); returns the written slice.
    pub fn exceptionLetters(self: *const DecimalContext, out: []u8) []const u8 {
        const n = self.flags.exceptionLetters(out);
        return out[0..n];
    }

    /// Parses a decimal string the IEEE 754 / GDAS way: an over-precision literal
    /// is rounded to 34 digits by this context's `rounding` (raising `inexact`),
    /// and a malformed string yields a quiet NaN with `invalidOperation` raised.
    pub fn parseOrNaN(self: *DecimalContext, text: []const u8) Decimal128 {
        var ctx = self.coreCtx();
        var out: D128 = undefined;
        const ok = core.d128_parse_ctx(text, &ctx, &out);
        self.flags = ctx.flags.*;
        return if (ok) .{ .core = out } else Decimal128.nan;
    }

    // Arithmetic (modifier-as-receiver): the context is the receiver, operands
    // are parameters; each rounds by `self.rounding` and records raised flags.

    /// `a + b`, rounded and flag-tracked through this context.
    pub fn add(self: *DecimalContext, a: Decimal128, b: Decimal128) Decimal128 {
        return self.run2(core.d128_add_ctx, a, b);
    }
    /// `a - b`, rounded and flag-tracked through this context.
    pub fn subtract(self: *DecimalContext, a: Decimal128, b: Decimal128) Decimal128 {
        return self.run2(core.d128_subtract_ctx, a, b);
    }
    /// `a * b`, rounded and flag-tracked through this context.
    pub fn multiply(self: *DecimalContext, a: Decimal128, b: Decimal128) Decimal128 {
        return self.run2(core.d128_multiply_ctx, a, b);
    }
    /// `a / b`, rounded and flag-tracked through this context.
    pub fn divide(self: *DecimalContext, a: Decimal128, b: Decimal128) Decimal128 {
        return self.run2(core.d128_divide_ctx, a, b);
    }

    /// `a × b + c` (fused multiply-add) with a single rounding, flag-tracked.
    pub fn fma(self: *DecimalContext, a: Decimal128, b: Decimal128, c: Decimal128) Decimal128 {
        var ctx = self.coreCtx();
        const r = core.d128_fma_ctx(a.core, b.core, c.core, &ctx);
        self.flags = ctx.flags.*;
        return .{ .core = r };
    }

    /// The square root of `x`, rounded and flag-tracked.
    pub fn squareRoot(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_sqrt_ctx, x);
    }
    /// `eˣ`, flag-tracked.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn exp(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_exp_ctx, x);
    }
    /// `10ˣ`, flag-tracked.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn exp10(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_exp10_ctx, x);
    }
    /// `ln x`, flag-tracked.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn ln(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_ln_ctx, x);
    }
    /// `log₁₀ x`, flag-tracked.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn log10(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_log10_ctx, x);
    }
    /// `ln(1 + x)`, flag-tracked.
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn lnp1(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_lnp1_ctx, x);
    }
    /// `log₂(1 + x)`, flag-tracked.
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn log2p1(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_log2p1_ctx, x);
    }
    /// `log₁₀(1 + x)`, flag-tracked.
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn log10p1(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_log10p1_ctx, x);
    }
    /// `eˣ − 1`, flag-tracked.
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn expm1(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_expm1_ctx, x);
    }
    /// `10ˣ − 1`, flag-tracked.
    /// Correctly rounded, except that a result very close to a rounding boundary
    /// can be 1 ulp off in a directed rounding mode (CrossPlatformArchitecture.md,
    /// “Transcendental accuracy”).
    pub fn exp10m1(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_exp10m1_ctx, x);
    }
    /// `x²` (`x × x`), flag-tracked.
    pub fn square(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_square_ctx, x);
    }
    /// `xˣ` for a decimal power (IEEE `pow`), flag-tracked.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn raisedTo(self: *DecimalContext, x: Decimal128, exponent: Decimal128) Decimal128 {
        return self.run2(core.d128_pow_ctx, x, exponent);
    }
    /// `xⁿ` for an integer power `n` (IEEE `pown`), flag-tracked.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn raisedToInt(self: *DecimalContext, x: Decimal128, n: i64) Decimal128 {
        return self.run1i(core.d128_pown_ctx, x, n);
    }
    /// The `n`th root of `x` (IEEE `rootn`), flag-tracked.
    /// Correctly rounded, except that for arguments very close to 1 (for `exp`
    /// and `exp10`, very close to 0) the result can be 1 ulp off, almost always in
    /// a directed rounding mode (CrossPlatformArchitecture.md, “Transcendental
    /// accuracy”).
    pub fn root(self: *DecimalContext, x: Decimal128, n: i64) Decimal128 {
        return self.run1i(core.d128_rootn_ctx, x, n);
    }
    /// `(1 + x)ⁿ` (IEEE `compound`), flag-tracked.
    pub fn compounded(self: *DecimalContext, x: Decimal128, n: i64) Decimal128 {
        return self.run1i(core.d128_compound_ctx, x, n);
    }

    /// `x` rounded to an integral by this context's direction, recording
    /// `inexact` if a fraction was discarded.
    pub fn roundToIntegral(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_roundToIntegralSignalInexact, x);
    }

    /// The truncating remainder of `a / b`, flag-tracked.
    pub fn remainderTrunc(self: *DecimalContext, a: Decimal128, b: Decimal128) Decimal128 {
        return self.run2(core.d128_remainderTrunc_ctx, a, b);
    }
    /// The IEEE 754 near remainder of `a / b`, flag-tracked.
    pub fn remainderNear(self: *DecimalContext, a: Decimal128, b: Decimal128) Decimal128 {
        return self.run2(core.d128_remainderNear_ctx, a, b);
    }
    /// The integer part of `a / b` (IEEE `divideInteger`), flag-tracked.
    pub fn integerDivided(self: *DecimalContext, a: Decimal128, b: Decimal128) Decimal128 {
        return self.run2(core.d128_divideInteger_ctx, a, b);
    }

    /// The lesser of `x` and `y`, ignoring a single NaN operand; flag-tracked.
    pub fn minimumNumber(self: *DecimalContext, x: Decimal128, y: Decimal128) Decimal128 {
        return self.run2(core.d128_minimumNumber_ctx, x, y);
    }
    /// The greater of `x` and `y`, ignoring a single NaN operand; flag-tracked.
    pub fn maximumNumber(self: *DecimalContext, x: Decimal128, y: Decimal128) Decimal128 {
        return self.run2(core.d128_maximumNumber_ctx, x, y);
    }
    /// The lesser-magnitude operand, ignoring a single NaN operand; flag-tracked.
    pub fn minimumMagnitudeNumber(self: *DecimalContext, x: Decimal128, y: Decimal128) Decimal128 {
        return self.run2(core.d128_minimumMagnitudeNumber_ctx, x, y);
    }
    /// The greater-magnitude operand, ignoring a single NaN operand; flag-tracked.
    pub fn maximumMagnitudeNumber(self: *DecimalContext, x: Decimal128, y: Decimal128) Decimal128 {
        return self.run2(core.d128_maximumMagnitudeNumber_ctx, x, y);
    }

    /// The lesser of `x` and `y`; NaN if either is NaN (IEEE `minimum`); flag-tracked
    /// (a signaling-NaN operand raises `invalidOperation`). Differs from
    /// `minimumNumber` only in quiet-NaN handling.
    pub fn minimum(self: *DecimalContext, x: Decimal128, y: Decimal128) Decimal128 {
        return self.run2(core.d128_minimum_ctx, x, y);
    }
    /// The greater of `x` and `y`; NaN if either is NaN (IEEE `maximum`); flag-tracked
    /// (a signaling-NaN operand raises `invalidOperation`). Differs from
    /// `maximumNumber` only in quiet-NaN handling.
    pub fn maximum(self: *DecimalContext, x: Decimal128, y: Decimal128) Decimal128 {
        return self.run2(core.d128_maximum_ctx, x, y);
    }
    /// The lesser-magnitude operand; NaN if either is NaN; flag-tracked
    /// (a signaling-NaN operand raises `invalidOperation`). Differs from
    /// `minimumMagnitudeNumber` only in quiet-NaN handling.
    pub fn minimumMagnitude(self: *DecimalContext, x: Decimal128, y: Decimal128) Decimal128 {
        return self.run2(core.d128_minimumMagnitude_ctx, x, y);
    }
    /// The greater-magnitude operand; NaN if either is NaN; flag-tracked
    /// (a signaling-NaN operand raises `invalidOperation`). Differs from
    /// `maximumMagnitudeNumber` only in quiet-NaN handling.
    pub fn maximumMagnitude(self: *DecimalContext, x: Decimal128, y: Decimal128) Decimal128 {
        return self.run2(core.d128_maximumMagnitude_ctx, x, y);
    }

    /// The adjusted (scientific) exponent of `x` as a `Decimal128` (IEEE `logB`),
    /// flag-tracked.
    pub fn logB(self: *DecimalContext, x: Decimal128) Decimal128 {
        var ctx = self.coreCtx();
        const r = core.d128_logB_ctxnull(x.core, &ctx);
        self.flags = ctx.flags.*;
        return .{ .core = r };
    }

    /// `x` re-expressed to share `other`'s quantum (IEEE `quantize`), flag-tracked.
    pub fn quantized(self: *DecimalContext, x: Decimal128, other: Decimal128) Decimal128 {
        return self.run2(core.d128_quantize_ctx, x, other);
    }
    /// `x` multiplied by `10ⁿ` (IEEE `scaleB`), flag-tracked.
    pub fn scaled(self: *DecimalContext, x: Decimal128, n: i64) Decimal128 {
        var ctx = self.coreCtx();
        const r = core.d128_scaleB_ctxnull(x.core, n, &ctx);
        self.flags = ctx.flags.*;
        return .{ .core = r };
    }
    /// `x`'s quantum exponent `q`. NaN/infinite operands raise `invalidOperation`
    /// and return an unspecified sentinel.
    pub fn quantumExponent(self: *DecimalContext, x: Decimal128) i64 {
        var ctx = self.coreCtx();
        const r = core.d128_quantumInt_ctxnull(x.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// `x` with trailing zeros stripped (IEEE `stripTrailingZeros`), flag-tracked.
    pub fn strippingTrailingZeros(self: *DecimalContext, x: Decimal128) Decimal128 {
        var ctx = self.coreCtx();
        const r = core.d128_stripTrailingZeros_ctx(x.core, 99, &ctx);
        self.flags = ctx.flags.*;
        return .{ .core = r };
    }

    /// The quiet IEEE 754 comparison of `a` to `b`, recording any raised flag.
    pub fn comparePartial(self: *DecimalContext, a: Decimal128, b: Decimal128) DecimalComparison {
        var ctx = self.coreCtx();
        const code = core.d128_comparePartial_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return DecimalComparison.fromCode(code);
    }
    /// The signaling IEEE 754 comparison of `a` to `b`: any NaN operand raises
    /// `invalidOperation` into this context.
    pub fn comparePartialSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) DecimalComparison {
        var ctx = self.coreCtx();
        const code = core.d128_comparePartialSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return DecimalComparison.fromCode(code);
    }
    /// Signaling predicate: `a == b`; any NaN operand raises `invalidOperation`
    /// into this context.
    pub fn isEqualSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isEqualSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// Signaling predicate: `a != b`; any NaN operand raises `invalidOperation`
    /// into this context.
    pub fn isNotEqualSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isNotEqualSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// Signaling predicate: `a < b`; any NaN operand raises `invalidOperation`
    /// into this context.
    pub fn isLessSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isLessSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// Signaling predicate: `a <= b`; any NaN operand raises `invalidOperation`
    /// into this context.
    pub fn isLessThanOrEqualSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isLessEqualSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// Signaling predicate: `a > b`; any NaN operand raises `invalidOperation`
    /// into this context.
    pub fn isGreaterSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isGreaterSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// Signaling predicate: `a >= b`; any NaN operand raises `invalidOperation`
    /// into this context.
    pub fn isGreaterThanOrEqualSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isGreaterEqualSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// Signaling predicate: either operand is NaN; any NaN operand raises `invalidOperation`
    /// into this context.
    pub fn isUnorderedSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isUnorderedSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// Signaling predicate: neither operand is NaN; any NaN operand raises `invalidOperation`
    /// into this context.
    pub fn isOrderedSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isOrderedSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// Signaling predicate: NOT(`a > b`); any NaN operand raises `invalidOperation`
    /// into this context.
    pub fn isNotGreaterSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isNotGreaterSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// Signaling predicate: NOT(`a < b`); any NaN operand raises `invalidOperation`
    /// into this context.
    pub fn isNotLessSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isNotLessSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// Signaling predicate: `a > b` or unordered; any NaN operand raises `invalidOperation`
    /// into this context.
    pub fn isGreaterUnorderedSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isGreaterUnorderedSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// Signaling predicate: `a < b` or unordered; any NaN operand raises `invalidOperation`
    /// into this context.
    pub fn isLessUnorderedSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isLessUnorderedSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }

    /// Converts `x` to `i64`, discarding any fraction by this context's rounding.
    /// Raises `invalidOperation` for a NaN/infinite/out-of-range operand.
    pub fn toInt64(self: *DecimalContext, x: Decimal128) i64 {
        var ctx = self.coreCtx();
        const r = switch (self.rounding) {
            .tiesToEven => core.d128_toInt64TiesToEven_ctxnull(x.core, &ctx),
            .tiesToAway => core.d128_toInt64TiesToAway_ctxnull(x.core, &ctx),
            .towardZero => core.d128_toInt64TowardZero_ctxnull(x.core, &ctx),
            .towardPositive => core.d128_toInt64TowardPositive_ctxnull(x.core, &ctx),
            .towardNegative => core.d128_toInt64TowardNegative_ctxnull(x.core, &ctx),
        };
        self.flags = ctx.flags.*;
        return r;
    }
    /// Like `toInt64`, but additionally raises `inexact` when a fraction is
    /// discarded (IEEE convertToIntegerExact).
    pub fn toInt64SignalingInexact(self: *DecimalContext, x: Decimal128) i64 {
        var ctx = self.coreCtx();
        const r = switch (self.rounding) {
            .tiesToEven => core.d128_toInt64TiesToEvenSignalInexact_ctxnull(x.core, &ctx),
            .tiesToAway => core.d128_toInt64TiesToAwaySignalInexact_ctxnull(x.core, &ctx),
            .towardZero => core.d128_toInt64TowardZeroSignalInexact_ctxnull(x.core, &ctx),
            .towardPositive => core.d128_toInt64TowardPositiveSignalInexact_ctxnull(x.core, &ctx),
            .towardNegative => core.d128_toInt64TowardNegativeSignalInexact_ctxnull(x.core, &ctx),
        };
        self.flags = ctx.flags.*;
        return r;
    }

    /// Converts `x` to `u64`, discarding any fraction by this context's rounding.
    /// Raises `invalidOperation` for a NaN/infinite/negative/out-of-range operand.
    pub fn toUInt64(self: *DecimalContext, x: Decimal128) u64 {
        var ctx = self.coreCtx();
        const r = switch (self.rounding) {
            .tiesToEven => core.d128_toUInt64TiesToEven_ctxnull(x.core, &ctx),
            .tiesToAway => core.d128_toUInt64TiesToAway_ctxnull(x.core, &ctx),
            .towardZero => core.d128_toUInt64TowardZero_ctxnull(x.core, &ctx),
            .towardPositive => core.d128_toUInt64TowardPositive_ctxnull(x.core, &ctx),
            .towardNegative => core.d128_toUInt64TowardNegative_ctxnull(x.core, &ctx),
        };
        self.flags = ctx.flags.*;
        return r;
    }
    /// Like `toUInt64`, but additionally raises `inexact` when a fraction is
    /// discarded (IEEE convertToIntegerExact).
    pub fn toUInt64SignalingInexact(self: *DecimalContext, x: Decimal128) u64 {
        var ctx = self.coreCtx();
        const r = switch (self.rounding) {
            .tiesToEven => core.d128_toUInt64TiesToEvenSignalInexact_ctxnull(x.core, &ctx),
            .tiesToAway => core.d128_toUInt64TiesToAwaySignalInexact_ctxnull(x.core, &ctx),
            .towardZero => core.d128_toUInt64TowardZeroSignalInexact_ctxnull(x.core, &ctx),
            .towardPositive => core.d128_toUInt64TowardPositiveSignalInexact_ctxnull(x.core, &ctx),
            .towardNegative => core.d128_toUInt64TowardNegativeSignalInexact_ctxnull(x.core, &ctx),
        };
        self.flags = ctx.flags.*;
        return r;
    }

    // Internal fan-out helpers: run a core `_ctx` op and re-absorb the sink.
    inline fn run1(self: *DecimalContext, comptime f: anytype, x: Decimal128) Decimal128 {
        var ctx = self.coreCtx();
        const r = f(x.core, &ctx);
        self.flags = ctx.flags.*;
        return .{ .core = r };
    }
    inline fn run2(self: *DecimalContext, comptime f: anytype, a: Decimal128, b: Decimal128) Decimal128 {
        var ctx = self.coreCtx();
        const r = f(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return .{ .core = r };
    }
    inline fn run1i(self: *DecimalContext, comptime f: anytype, x: Decimal128, n: i64) Decimal128 {
        var ctx = self.coreCtx();
        const r = f(x.core, n, &ctx);
        self.flags = ctx.flags.*;
        return .{ .core = r };
    }
};
