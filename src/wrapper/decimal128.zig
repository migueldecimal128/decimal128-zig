// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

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

/// A rounding direction for inexact results: the five IEEE 754-2019 directions
/// plus two from the General Decimal Arithmetic Specification (GDAS), round-up
/// (`awayFromZero`) and round-05up (`round05Up`).
///
/// The wrapper face of the core's `Round` codes (CrossPlatformArchitecture.md Section 6.4); the raw
/// values mirror the core ordering exactly.
pub const Rounding = enum(i64) {
    /// Round to nearest, ties to even.
    tiesToEven = 0,
    /// Round to nearest, ties away from zero.
    tiesToAway = 1,
    /// Round toward zero (truncate).
    towardZero = 2,
    /// Round toward positive infinity (ceiling).
    towardPositive = 3,
    /// Round toward negative infinity (floor).
    towardNegative = 4,
    /// Round away from zero whenever any discarded digit is nonzero
    /// (GDAS round-up).
    awayFromZero = 5,
    /// Round away from zero only when the kept last digit is 0 or 5, otherwise
    /// truncate (GDAS round-05up). Rounding at a longer precision this way and
    /// then rounding again to a shorter one gives the same result as rounding
    /// once, without double rounding.
    round05Up = 6,

    /// Bridge to the package-internal `Round` value.
    inline fn coreRound(self: Rounding) Round {
        return Round.from_code(@intFromEnum(self));
    }

    /// Bridge from a package-internal `Round` value.
    pub inline fn fromCore(r: Round) Rounding {
        return @enumFromInt(r.code);
    }

    // Arithmetic on the rounding direction (modifier-as-receiver): the direction
    // is the receiver, the operands are parameters. Each rounds in `self`'s
    // direction and raises no flags — the no-flag counterpart of the
    // `DecimalContext` arithmetic. WrapperLayer.md §11. add, subtract, multiply and
    // quantized are inline, so the core's one-word entry lands in the caller, as C's does.

    /// `a + b`, rounded in this direction.
    pub inline fn add(self: Rounding, a: Decimal128, b: Decimal128) Decimal128 {
        return .{ .core = core.d128_add_rnd(a.core, b.core, self.coreRound()) };
    }
    /// `a - b`, rounded in this direction.
    pub inline fn subtract(self: Rounding, a: Decimal128, b: Decimal128) Decimal128 {
        return .{ .core = core.d128_subtract_rnd(a.core, b.core, self.coreRound()) };
    }
    /// `a * b`, rounded in this direction.
    pub inline fn multiply(self: Rounding, a: Decimal128, b: Decimal128) Decimal128 {
        return .{ .core = core.d128_multiply_rnd(a.core, b.core, self.coreRound()) };
    }
    /// `a / b`, rounded in this direction.
    pub inline fn divide(self: Rounding, a: Decimal128, b: Decimal128) Decimal128 {
        return .{ .core = core.d128_divide_rnd(a.core, b.core, self.coreRound()) };
    }

    /// `x` rounded to an integral (no fractional digits) in this direction. Quiet -- raises no
    /// flags.
    pub fn roundToIntegral(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_roundToIntegral_rnd(x.core, self.coreRound()) };
    }

    /// `x` re-expressed to share `other`'s quantum (IEEE `quantize`), rounding the coefficient in
    /// this direction. Quiet -- raises no flags.
    pub inline fn quantized(self: Rounding, x: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_quantize_rnd(x.core, other.core, self.coreRound()) };
    }

    /// Converts `x` to `i64`, discarding any fraction in this direction, with no flag tracking. A
    /// NaN/infinite/out-of-range operand returns an unspecified sentinel.
    pub fn toInt64(self: Rounding, x: Decimal128) i64 {
        return switch (self) {
            .tiesToEven => core.d128_toInt64TiesToEven_ctxnull(x.core, null),
            .tiesToAway => core.d128_toInt64TiesToAway_ctxnull(x.core, null),
            .towardZero => core.d128_toInt64TowardZero_ctxnull(x.core, null),
            .towardPositive => core.d128_toInt64TowardPositive_ctxnull(x.core, null),
            .towardNegative => core.d128_toInt64TowardNegative_ctxnull(x.core, null),
            .awayFromZero, .round05Up => core.d128_toInt64_rnd_ctxnull(x.core, self.coreRound(), null),
        };
    }

    /// Like `toInt64`, but the signaling form (IEEE convertToIntegerExact). Without a context there
    /// is no sink, so the `inexact` signal is dropped; use `DecimalContext.toInt64SignalingInexact`
    /// to capture it.
    pub fn toInt64SignalingInexact(self: Rounding, x: Decimal128) i64 {
        return switch (self) {
            .tiesToEven => core.d128_toInt64TiesToEvenSignalInexact_ctxnull(x.core, null),
            .tiesToAway => core.d128_toInt64TiesToAwaySignalInexact_ctxnull(x.core, null),
            .towardZero => core.d128_toInt64TowardZeroSignalInexact_ctxnull(x.core, null),
            .towardPositive => core.d128_toInt64TowardPositiveSignalInexact_ctxnull(x.core, null),
            .towardNegative => core.d128_toInt64TowardNegativeSignalInexact_ctxnull(x.core, null),
            .awayFromZero, .round05Up => core.d128_toInt64SignalInexact_rnd_ctxnull(x.core, self.coreRound(), null),
        };
    }

    /// Converts `x` to `u64`, discarding any fraction in this direction, with no flag tracking. A
    /// NaN/infinite/negative/out-of-range operand returns an unspecified sentinel (`0`); guard with
    /// `x.fitsUInt64` if that matters.
    pub fn toUInt64(self: Rounding, x: Decimal128) u64 {
        return switch (self) {
            .tiesToEven => core.d128_toUInt64TiesToEven_ctxnull(x.core, null),
            .tiesToAway => core.d128_toUInt64TiesToAway_ctxnull(x.core, null),
            .towardZero => core.d128_toUInt64TowardZero_ctxnull(x.core, null),
            .towardPositive => core.d128_toUInt64TowardPositive_ctxnull(x.core, null),
            .towardNegative => core.d128_toUInt64TowardNegative_ctxnull(x.core, null),
            .awayFromZero, .round05Up => core.d128_toUInt64_rnd_ctxnull(x.core, self.coreRound(), null),
        };
    }

    /// Like `toUInt64`, but the signaling form (IEEE convertToIntegerExact). Without a context
    /// there is no sink, so the `inexact` signal is dropped; use
    /// `DecimalContext.toUInt64SignalingInexact` to capture it.
    pub fn toUInt64SignalingInexact(self: Rounding, x: Decimal128) u64 {
        return switch (self) {
            .tiesToEven => core.d128_toUInt64TiesToEvenSignalInexact_ctxnull(x.core, null),
            .tiesToAway => core.d128_toUInt64TiesToAwaySignalInexact_ctxnull(x.core, null),
            .towardZero => core.d128_toUInt64TowardZeroSignalInexact_ctxnull(x.core, null),
            .towardPositive => core.d128_toUInt64TowardPositiveSignalInexact_ctxnull(x.core, null),
            .towardNegative => core.d128_toUInt64TowardNegativeSignalInexact_ctxnull(x.core, null),
            .awayFromZero, .round05Up => core.d128_toUInt64SignalInexact_rnd_ctxnull(x.core, self.coreRound(), null),
        };
    }

    // Math family on the rounding direction (flag-free): the direction is the
    // receiver, the operand(s) are parameters, and no flags are raised — the
    // no-flag counterpart of the `DecimalContext` math. WrapperLayer.md §11.

    /// The square root of `x`, rounded in this direction.
    pub fn squareRoot(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_sqrt_rnd(x.core, self.coreRound()) };
    }
    /// `a * b + c` (fused multiply-add) with a single rounding in this direction.
    pub fn fma(self: Rounding, a: Decimal128, b: Decimal128, c: Decimal128) Decimal128 {
        return .{ .core = core.d128_fma_rnd(a.core, b.core, c.core, self.coreRound()) };
    }
    /// `x^2` (`x * x`), rounded in this direction.
    pub fn square(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_square_rnd(x.core, self.coreRound()) };
    }
    /// `e^x`, rounded in this direction. Correctly rounded in every rounding direction.
    pub fn exp(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp_rnd(x.core, self.coreRound()) };
    }
    /// `10^x`, rounded in this direction. Correctly rounded in every rounding direction.
    pub fn exp10(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp10_rnd(x.core, self.coreRound()) };
    }
    /// `ln x`, rounded in this direction. Correctly rounded in every rounding direction.
    pub fn log(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_log_rnd(x.core, self.coreRound()) };
    }
    /// `log10 x`, rounded in this direction. Correctly rounded in every rounding direction.
    pub fn log10(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_log10_rnd(x.core, self.coreRound()) };
    }
    /// `ln(1 + x)`, rounded in this direction. Correctly rounded in every rounding direction.
    pub fn logp1(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_logp1_rnd(x.core, self.coreRound()) };
    }
    /// `log2(1 + x)`, rounded in this direction. Correctly rounded in every rounding direction.
    pub fn log2p1(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_log2p1_rnd(x.core, self.coreRound()) };
    }
    /// `log10(1 + x)`, rounded in this direction. Correctly rounded in every rounding direction.
    pub fn log10p1(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_log10p1_rnd(x.core, self.coreRound()) };
    }
    /// `e^x - 1`, rounded in this direction. Correctly rounded in every rounding direction.
    pub fn expm1(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_expm1_rnd(x.core, self.coreRound()) };
    }
    /// `10^x - 1`, rounded in this direction. Correctly rounded in every rounding direction.
    pub fn exp10m1(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp10m1_rnd(x.core, self.coreRound()) };
    }
    /// `2^x`, rounded in this direction. Correctly rounded in every rounding direction.
    pub fn exp2(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp2_rnd(x.core, self.coreRound()) };
    }
    /// `2^x - 1`, rounded in this direction. Correctly rounded in every rounding direction.
    pub fn exp2m1(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp2m1_rnd(x.core, self.coreRound()) };
    }
    /// `log2 x`, rounded in this direction. Correctly rounded in every rounding direction.
    pub fn log2(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_log2_rnd(x.core, self.coreRound()) };
    }
    /// `1/sqrt(x)` (IEEE 754 `rSqrt`), rounded in this direction. Correctly rounded in every
    /// rounding direction.
    pub fn rSqrt(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_rSqrt_rnd(x.core, self.coreRound()) };
    }
    /// `sqrt(x^2 + y^2)` (IEEE 754 `hypot`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn hypot(self: Rounding, x: Decimal128, y: Decimal128) Decimal128 {
        return .{ .core = core.d128_hypot_rnd(x.core, y.core, self.coreRound()) };
    }
    /// `sinh x`, the hyperbolic sine (IEEE 754 `sinh`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn sinh(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_sinh_rnd(x.core, self.coreRound()) };
    }
    /// `cosh x`, the hyperbolic cosine (IEEE 754 `cosh`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn cosh(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_cosh_rnd(x.core, self.coreRound()) };
    }
    /// `tanh x`, the hyperbolic tangent (IEEE 754 `tanh`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn tanh(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_tanh_rnd(x.core, self.coreRound()) };
    }
    /// `asinh x`, the inverse hyperbolic sine (IEEE 754 `asinh`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn asinh(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_asinh_rnd(x.core, self.coreRound()) };
    }
    /// `acosh x`, the inverse hyperbolic cosine (IEEE 754 `acosh`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn acosh(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_acosh_rnd(x.core, self.coreRound()) };
    }
    /// `atanh x`, the inverse hyperbolic tangent (IEEE 754 `atanh`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn atanh(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_atanh_rnd(x.core, self.coreRound()) };
    }
    /// `sin x`, the sine of x (x in radians) (IEEE 754 `sin`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn sin(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_sin_rnd(x.core, self.coreRound()) };
    }
    /// `cos x`, the cosine of x (x in radians) (IEEE 754 `cos`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn cos(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_cos_rnd(x.core, self.coreRound()) };
    }
    /// `tan x`, the tangent of x (x in radians) (IEEE 754 `tan`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn tan(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_tan_rnd(x.core, self.coreRound()) };
    }
    /// `sinPi(x)` = `sin pi x`, the sine of pi times x (IEEE 754 `sinPi`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn sinPi(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_sinPi_rnd(x.core, self.coreRound()) };
    }
    /// `cosPi(x)` = `cos pi x`, the cosine of pi times x (IEEE 754 `cosPi`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn cosPi(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_cosPi_rnd(x.core, self.coreRound()) };
    }
    /// `tanPi(x)` = `tan pi x`, the tangent of pi times x (IEEE 754 `tanPi`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn tanPi(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_tanPi_rnd(x.core, self.coreRound()) };
    }
    /// `asin x`, the arcsine of x in radians (IEEE 754 `asin`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn asin(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_asin_rnd(x.core, self.coreRound()) };
    }
    /// `acos x`, the arccosine of x in radians (IEEE 754 `acos`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn acos(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_acos_rnd(x.core, self.coreRound()) };
    }
    /// `atan x`, the arctangent of x in radians (IEEE 754 `atan`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn atan(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_atan_rnd(x.core, self.coreRound()) };
    }
    /// `asinPi(x)` = `asin(x) / pi`, the arcsine of x in half-revolutions (IEEE 754 `asinPi`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn asinPi(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_asinPi_rnd(x.core, self.coreRound()) };
    }
    /// `acosPi(x)` = `acos(x) / pi`, the arccosine of x in half-revolutions (IEEE 754 `acosPi`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn acosPi(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_acosPi_rnd(x.core, self.coreRound()) };
    }
    /// `atanPi(x)` = `atan(x) / pi`, the arctangent of x in half-revolutions (IEEE 754 `atanPi`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn atanPi(self: Rounding, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_atanPi_rnd(x.core, self.coreRound()) };
    }
    /// `atan2(y, x)`, the angle of the point (x, y) in radians (IEEE 754 `atan2`), rounded in this
    /// direction. y comes first. Correctly rounded in every rounding direction.
    pub fn atan2(self: Rounding, y: Decimal128, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_atan2_rnd(y.core, x.core, self.coreRound()) };
    }
    /// `atan2Pi(y, x)`, the angle of the point (x, y) in half-revolutions (IEEE 754 `atan2Pi`), rounded in this
    /// direction. y comes first. Correctly rounded in every rounding direction.
    pub fn atan2Pi(self: Rounding, y: Decimal128, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_atan2Pi_rnd(y.core, x.core, self.coreRound()) };
    }
    /// `x^n` for an integer power `n` (IEEE 754 `pown`), rounded in this direction. Correctly
    /// rounded in every rounding direction.
    pub fn pown(self: Rounding, x: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_pown_rnd(x.core, n, self.coreRound()) };
    }
    /// `x^exponent` for a decimal power `exponent` (IEEE 754 `pow`), rounded in this direction.
    /// Correctly rounded in every rounding direction.
    pub fn pow(self: Rounding, x: Decimal128, exponent: Decimal128) Decimal128 {
        return .{ .core = core.d128_pow_rnd(x.core, exponent.core, self.coreRound()) };
    }
    /// `x^exponent` as `exp(exponent * log(x))` (IEEE 754 `powr`: no negative `x`), rounded in
    /// this direction. Correctly rounded in every rounding direction.
    pub fn powr(self: Rounding, x: Decimal128, exponent: Decimal128) Decimal128 {
        return .{ .core = core.d128_powr_rnd(x.core, exponent.core, self.coreRound()) };
    }
    /// The `n`th root of `x` (IEEE 754 `rootn`), rounded in this direction. Correctly rounded in
    /// every rounding direction.
    pub fn rootn(self: Rounding, x: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_rootn_rnd(x.core, n, self.coreRound()) };
    }
    /// `(1 + x)^n` (IEEE 754 `compound`), rounded in this direction.
    pub fn compound(self: Rounding, x: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_compound_rnd(x.core, n, self.coreRound()) };
    }
};

// MARK: - Decimal128

/// An IEEE 754-2019 decimal128 floating-point value.
///
/// `Decimal128` is the public face of the library: it wraps the internal engine value and adapts it
/// to the language's conventions.
///
/// The bare arithmetic operations (`+ - * /`) round ties-to-even with no flag tracking. For an
/// explicit rounding direction use the `Rounding` methods; to also record IEEE 754 exception flags
/// use the `DecimalContext` methods.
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

    /// Creates a value exactly equal to the given integer.
    pub inline fn fromInt(value: i64) Decimal128 {
        return .{ .core = core.d128_fromInt64(value) };
    }

    /// `n * 10^qExp`, with `n` the signed coefficient and `qExp` the quantum exponent:
    /// `fromIntQExp(1234, -2)` is 12.34 with quantum 0.01. A DECIMAL(p, s) column gives
    /// `qExp = -s`. For a `qExp` in -6176..6111 the result is exact and keeps `qExp` as its
    /// quantum; outside that range it is `scaled` of `n` (IEEE `scaleB`), ties to even, with no
    /// flag tracking. A zero `n` gives +0. For flag tracking and other rounding directions use
    /// `DecimalContext.fromIntQExp`.
    pub inline fn fromIntQExp(n: i64, qExp: i64) Decimal128 {
        return .{ .core = core.d128_fromInt64QExp_ctxnull(n, qExp, null) };
    }

    /// A value exactly equal to the given unsigned integer.
    pub inline fn fromUInt(value: u64) Decimal128 {
        return .{ .core = core.d128_fromUInt64(value) };
    }

    /// Parses a decimal string (e.g. `"3.14"`, `"-1E+10"`, `"Infinity"`,
    /// `"NaN"`). Returns `null` if the text is not a valid decimal128 string.
    pub fn parse(text: []const u8) ?Decimal128 {
        var out: D128 = undefined;
        if (core.d128_parse(&out, text)) return .{ .core = out };
        return null;
    }

    /// Parses a decimal string, returning a quiet NaN instead of `null` when the text is not a
    /// valid decimal128 string. Rounds ties-to-even and raises no flags -- the only difference from
    /// `parse` is that failure is reported in-band as a NaN rather than as `null`. For IEEE/GDAS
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
        return core.d128_isNaN(self.core);
    }
    /// `true` if this value is a signaling NaN.
    pub inline fn isSignalingNaN(self: Decimal128) bool {
        return core.d128_isSignaling(self.core);
    }
    /// `true` if this value is finite (neither infinite nor NaN).
    pub inline fn isFinite(self: Decimal128) bool {
        return core.d128_isFinite(self.core);
    }
    /// `true` if this value is positive or negative infinity.
    pub inline fn isInfinite(self: Decimal128) bool {
        return core.d128_isInfinite(self.core);
    }
    /// `true` if this value is positive or negative zero.
    pub inline fn isZero(self: Decimal128) bool {
        return core.d128_isZero(self.core);
    }
    /// `true` if this value is finite, nonzero, and not subnormal.
    pub inline fn isNormal(self: Decimal128) bool {
        return core.d128_isNormal(self.core);
    }
    /// `true` if this value is finite, nonzero, and below the normal range (reduced precision).
    pub inline fn isSubnormal(self: Decimal128) bool {
        return core.d128_isSubnormal(self.core);
    }
    /// `true` if this value is in canonical encoding (always `true` for the library's internal
    /// representation).
    pub inline fn isCanonical(self: Decimal128) bool {
        return core.d128_isCanonical(self.core);
    }
    /// `true` if the sign of this value is negative. NaN and zero carry a sign like any other value.
    pub inline fn isSignNegative(self: Decimal128) bool {
        return core.d128_isSignMinus(self.core);
    }
    /// The IEEE 754 class of this value.
    pub inline fn decimalClass(self: Decimal128) DecimalClass {
        return @enumFromInt(core.d128_ieeeClass(self.core));
    }

    // MARK: - Bare arithmetic (ties-to-even, quiet — no flags)
    // add, subtract, multiply and quantized are inline, so the core's one-word entry lands
    // in the caller, as C's does.

    /// The sum of the operands, rounded ties-to-even, with no flag tracking.
    pub inline fn add(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_add_tte(self.core, other.core) };
    }
    /// The difference of the operands, rounded ties-to-even, with no flag tracking.
    pub inline fn subtract(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_subtract_tte(self.core, other.core) };
    }
    /// The product of the operands, rounded ties-to-even, with no flag tracking.
    pub inline fn multiply(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_multiply_tte(self.core, other.core) };
    }
    /// The quotient of the operands, rounded ties-to-even, with no flag tracking.
    pub inline fn divide(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_divide_tte(self.core, other.core) };
    }

    /// The magnitude (absolute value).
    pub fn magnitude(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_abs(self.core) };
    }
    /// Bit-level negation: the operand with its sign flipped. Never rounds and raises no flags.
    pub fn negated(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_negate(self.core) };
    }

    // MARK: - Bare math (ties-to-even, quiet)

    /// The square root, rounded ties-to-even.
    pub fn squareRoot(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_sqrt_tte(self.core) };
    }
    /// This value squared (`self * self`), rounded ties-to-even.
    pub fn square(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_square_tte(self.core) };
    }
    /// `self + (a * b)` computed with a single rounding (ties-to-even).
    pub fn addingProduct(self: Decimal128, a: Decimal128, b: Decimal128) Decimal128 {
        return .{ .core = core.d128_fma_tte(a.core, b.core, self.core) };
    }
    /// e raised to this value (`e^x`), rounded ties-to-even. Correctly rounded in every rounding
    /// direction.
    pub fn exp(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp_tte(self.core) };
    }
    /// 10 raised to this value (`10^x`), rounded ties-to-even. Correctly rounded in every rounding
    /// direction.
    pub fn exp10(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp10_tte(self.core) };
    }
    /// The natural logarithm (`ln x`), rounded ties-to-even. Correctly rounded in every rounding
    /// direction.
    pub fn log(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_log_tte(self.core) };
    }
    /// The base-10 logarithm (`log10 x`), rounded ties-to-even. Correctly rounded in every rounding
    /// direction.
    pub fn log10(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_log10_tte(self.core) };
    }
    /// The natural logarithm of one plus this value (`ln(1 + x)`), accurate for x near 0 where
    /// computing `log` of `1 + x` would lose digits, rounded ties-to-even (IEEE 754 `logp1`).
    /// Correctly rounded in every rounding direction.
    pub fn logp1(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_logp1_tte(self.core) };
    }
    /// The base-2 logarithm of one plus this value (`log2(1 + x)`), rounded ties-to-even (IEEE 754
    /// `log2p1`). Correctly rounded in every rounding direction.
    pub fn log2p1(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_log2p1_tte(self.core) };
    }
    /// The base-10 logarithm of one plus this value (`log10(1 + x)`), rounded ties-to-even (IEEE
    /// 754 `log10p1`). Correctly rounded in every rounding direction.
    pub fn log10p1(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_log10p1_tte(self.core) };
    }
    /// `e` raised to this value, minus one (`e^x - 1`), accurate for x near 0 where computing
    /// `exp(x) - 1` would cancel, rounded ties-to-even (IEEE 754 `expm1`). Correctly rounded in
    /// every rounding direction.
    pub fn expm1(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_expm1_tte(self.core) };
    }
    /// 10 raised to this value, minus one (`10^x - 1`), rounded ties-to-even (IEEE 754 `exp10m1`).
    /// Correctly rounded in every rounding direction.
    pub fn exp10m1(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp10m1_tte(self.core) };
    }
    /// 2 raised to this value (`2^x`), rounded ties-to-even (IEEE 754 `exp2`). Correctly rounded
    /// in every rounding direction.
    pub fn exp2(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp2_tte(self.core) };
    }
    /// 2 raised to this value, minus one (`2^x - 1`), rounded ties-to-even (IEEE 754 `exp2m1`).
    /// Correctly rounded in every rounding direction.
    pub fn exp2m1(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_exp2m1_tte(self.core) };
    }
    /// The base-2 logarithm (`log2 x`), rounded ties-to-even (IEEE 754 `log2`). Correctly
    /// rounded in every rounding direction.
    pub fn log2(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_log2_tte(self.core) };
    }
    /// The reciprocal of the square root (`1/sqrt(x)`), rounded ties-to-even (IEEE 754
    /// `rSqrt`). Correctly rounded in every rounding direction.
    pub fn rSqrt(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_rSqrt_tte(self.core) };
    }
    /// `sqrt(self^2 + other^2)` without intermediate overflow or underflow, rounded
    /// ties-to-even (IEEE 754 `hypot`). Correctly rounded in every rounding direction.
    pub fn hypot(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_hypot_tte(self.core, other.core) };
    }
    /// The hyperbolic sine of this value (`sinh x`), rounded ties-to-even (IEEE 754
    /// `sinh`). Correctly rounded in every rounding direction.
    pub fn sinh(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_sinh_tte(self.core) };
    }
    /// The hyperbolic cosine of this value (`cosh x`), rounded ties-to-even (IEEE 754
    /// `cosh`). Correctly rounded in every rounding direction.
    pub fn cosh(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_cosh_tte(self.core) };
    }
    /// The hyperbolic tangent of this value (`tanh x`), rounded ties-to-even (IEEE 754
    /// `tanh`). Correctly rounded in every rounding direction.
    pub fn tanh(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_tanh_tte(self.core) };
    }
    /// The inverse hyperbolic sine of this value (`asinh x`), rounded ties-to-even (IEEE 754
    /// `asinh`). Correctly rounded in every rounding direction.
    pub fn asinh(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_asinh_tte(self.core) };
    }
    /// The inverse hyperbolic cosine of this value (`acosh x`), rounded ties-to-even (IEEE 754
    /// `acosh`). Correctly rounded in every rounding direction.
    pub fn acosh(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_acosh_tte(self.core) };
    }
    /// The inverse hyperbolic tangent of this value (`atanh x`), rounded ties-to-even (IEEE 754
    /// `atanh`). Correctly rounded in every rounding direction.
    pub fn atanh(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_atanh_tte(self.core) };
    }
    /// The sine of this value, in radians (`sin x`), rounded ties-to-even (IEEE 754
    /// `sin`). Correctly rounded in every rounding direction.
    pub fn sin(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_sin_tte(self.core) };
    }
    /// The cosine of this value, in radians (`cos x`), rounded ties-to-even (IEEE 754
    /// `cos`). Correctly rounded in every rounding direction.
    pub fn cos(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_cos_tte(self.core) };
    }
    /// The tangent of this value, in radians (`tan x`), rounded ties-to-even (IEEE 754
    /// `tan`). Correctly rounded in every rounding direction.
    pub fn tan(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_tan_tte(self.core) };
    }
    /// The sine of pi times this value (`sinPi(x)` = `sin pi x`), rounded ties-to-even (IEEE 754
    /// `sinPi`). Correctly rounded in every rounding direction.
    pub fn sinPi(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_sinPi_tte(self.core) };
    }
    /// The cosine of pi times this value (`cosPi(x)` = `cos pi x`), rounded ties-to-even (IEEE 754
    /// `cosPi`). Correctly rounded in every rounding direction.
    pub fn cosPi(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_cosPi_tte(self.core) };
    }
    /// The tangent of pi times this value (`tanPi(x)` = `tan pi x`), rounded ties-to-even (IEEE 754
    /// `tanPi`). Correctly rounded in every rounding direction.
    pub fn tanPi(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_tanPi_tte(self.core) };
    }
    /// The arcsine of this value, in radians (`asin x`), rounded ties-to-even (IEEE 754
    /// `asin`). Correctly rounded in every rounding direction.
    pub fn asin(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_asin_tte(self.core) };
    }
    /// The arccosine of this value, in radians (`acos x`), rounded ties-to-even (IEEE 754
    /// `acos`). Correctly rounded in every rounding direction.
    pub fn acos(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_acos_tte(self.core) };
    }
    /// The arctangent of this value, in radians (`atan x`), rounded ties-to-even (IEEE 754
    /// `atan`). Correctly rounded in every rounding direction.
    pub fn atan(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_atan_tte(self.core) };
    }
    /// The arcsine of this value in half-revolutions (`asinPi(x)` = `asin(x) / pi`), rounded ties-to-even (IEEE 754
    /// `asinPi`). Correctly rounded in every rounding direction.
    pub fn asinPi(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_asinPi_tte(self.core) };
    }
    /// The arccosine of this value in half-revolutions (`acosPi(x)` = `acos(x) / pi`), rounded ties-to-even (IEEE 754
    /// `acosPi`). Correctly rounded in every rounding direction.
    pub fn acosPi(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_acosPi_tte(self.core) };
    }
    /// The arctangent of this value in half-revolutions (`atanPi(x)` = `atan(x) / pi`), rounded ties-to-even (IEEE 754
    /// `atanPi`). Correctly rounded in every rounding direction.
    pub fn atanPi(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_atanPi_tte(self.core) };
    }
    /// The angle of the point (x, y) in radians, this value being y (`atan2(self, x)`), rounded
    /// ties-to-even (IEEE 754 `atan2`). Correctly rounded in every rounding direction.
    pub fn atan2(self: Decimal128, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_atan2_tte(self.core, x.core) };
    }
    /// The angle of the point (x, y) in half-revolutions, this value being y (`atan2Pi(self, x)`), rounded
    /// ties-to-even (IEEE 754 `atan2Pi`). Correctly rounded in every rounding direction.
    pub fn atan2Pi(self: Decimal128, x: Decimal128) Decimal128 {
        return .{ .core = core.d128_atan2Pi_tte(self.core, x.core) };
    }
    /// This value raised to the integer power `n` (`self^n`), rounded ties-to-even (IEEE 754
    /// `pown`). Correctly rounded in every rounding direction.
    pub fn pown(self: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_pown_tte(self.core, n) };
    }
    /// This value raised to the decimal power `exponent` (`self^exponent`), rounded ties-to-even
    /// (IEEE 754 `pow`). A negative base with a non-integer exponent yields NaN
    /// (`invalidOperation`). Correctly rounded in every rounding direction.
    pub fn pow(self: Decimal128, exponent: Decimal128) Decimal128 {
        return .{ .core = core.d128_pow_tte(self.core, exponent.core) };
    }
    /// This value raised to the decimal power `exponent` as `exp(exponent * log(self))`, rounded
    /// ties-to-even (IEEE 754 `powr`). A negative base yields NaN (`invalidOperation`), as do
    /// `powr(±0, ±0)`, `powr(+inf, ±0)` and `powr(1, ±inf)`. Correctly rounded in every rounding
    /// direction.
    pub fn powr(self: Decimal128, exponent: Decimal128) Decimal128 {
        return .{ .core = core.d128_powr_tte(self.core, exponent.core) };
    }
    /// The `n`th root of this value (`self^(1/n)`), rounded ties-to-even (IEEE 754 `rootn`). An
    /// even-degree root of a negative value yields NaN (`invalidOperation`); `n` must be non-zero.
    /// Correctly rounded in every rounding direction.
    pub fn rootn(self: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_rootn_tte(self.core, n) };
    }
    /// `(1 + self)` raised to the integer power `n` (IEEE 754 `compound`), rounded ties-to-even --
    /// the compound growth of a rate `self` over `n` periods. `self` must be >= -1 (else NaN,
    /// `invalidOperation`).
    pub fn compound(self: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_compound_tte(self.core, n) };
    }
    /// The truncating remainder of `self / other` -- quotient truncated toward zero (fmod / C `%`
    /// semantics).
    pub fn remainderTrunc(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_remainderTrunc(self.core, other.core) };
    }
    /// The IEEE 754 near remainder of `self / other` -- quotient rounded to nearest, ties to even.
    pub fn remainderNear(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_remainderNear(self.core, other.core) };
    }
    /// The integer part of `self / other`, truncated toward zero (IEEE 754 `divideInteger` / GDAS
    /// divide-integer), rounded ties-to-even.
    pub fn integerDivided(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_divideInteger(self.core, other.core) };
    }
    /// The adjusted (scientific) exponent of this value as a `Decimal128` (IEEE 754 `logB`):
    /// `floor(log10|self|)` for finite nonzero values, `-inf` for zero, `+inf` for infinity, NaN
    /// for NaN.
    pub fn logB(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_logB_ctxnull(self.core, null) };
    }

    // MARK: - Rounding / quantum (bare)

    /// This value rounded to an integral (no fractional digits), ties-to-even, quiet -- raises no
    /// flags. For a different direction use a `Rounding` value's `roundToIntegral`; for flag
    /// tracking use `DecimalContext.roundToIntegral`.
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
    /// This value multiplied by `10^n` by adjusting the exponent (IEEE `scaleB`), without changing
    /// the coefficient when it stays in range.
    pub fn scaled(self: Decimal128, n: i64) Decimal128 {
        return .{ .core = core.d128_scaleB_ctxnull(self.core, n, null) };
    }
    /// This value re-expressed to have the same quantum (exponent) as `other`, rounding the
    /// coefficient as needed (IEEE `quantize`).
    pub inline fn quantized(self: Decimal128, other: Decimal128) Decimal128 {
        return .{ .core = core.d128_quantize_tte(self.core, other.core) };
    }
    /// `true` if this value and `other` already share the same quantum (exponent).
    pub fn hasSameQuantum(self: Decimal128, other: Decimal128) bool {
        return core.d128_isSameQuantum(self.core, other.core);
    }
    /// This value's quantum exponent `q` (its quantum is `1 * 10^q`), with no flag tracking.
    /// NaN/infinite operands return an unspecified sentinel; use `DecimalContext.quantumExponent`
    /// to capture `invalidOperation`.
    pub fn quantumExponent(self: Decimal128) i64 {
        return core.d128_quantumInt_ctxnull(self.core, null);
    }
    /// This value with all trailing decimal zeros removed from the coefficient (exponent raised to
    /// match), preserving the numeric value (IEEE 754 `stripTrailingZeros`). Zeros collapse to
    /// canonical `0E+0`.
    pub fn strippingTrailingZeros(self: Decimal128) Decimal128 {
        return .{ .core = core.d128_stripTrailingZeros(self.core, 99) };
    }

    // MARK: - Ordering / comparison

    /// The lesser of `x` and `y`; NaN if either is NaN.
    pub fn minimum(x: Decimal128, y: Decimal128) Decimal128 {
        return .{ .core = core.d128_minimum(x.core, y.core) };
    }
    /// The greater of `x` and `y`; NaN if either is NaN.
    pub fn maximum(x: Decimal128, y: Decimal128) Decimal128 {
        return .{ .core = core.d128_maximum(x.core, y.core) };
    }
    /// The operand with the lesser magnitude (NaN if either is NaN).
    pub fn minimumMagnitude(x: Decimal128, y: Decimal128) Decimal128 {
        return .{ .core = core.d128_minimumMagnitude(x.core, y.core) };
    }
    /// The operand with the greater magnitude (NaN if either is NaN).
    pub fn maximumMagnitude(x: Decimal128, y: Decimal128) Decimal128 {
        return .{ .core = core.d128_maximumMagnitude(x.core, y.core) };
    }
    /// The lesser of `x` and `y`, ignoring a single NaN operand.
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

    /// The quiet IEEE 754 partial comparison of `self` to `other`. NaN operands yield `unordered`;
    /// a signaling-NaN operand additionally raises `invalidOperation` -- use
    /// `DecimalContext.comparePartial` to capture that flag.
    pub fn comparePartial(self: Decimal128, other: Decimal128) DecimalComparison {
        return DecimalComparison.fromCode(core.d128_cmp754Quiet(self.core, other.core));
    }
    /// `true` if `self == other` under IEEE rules (`+0 == -0`, NaN compares unequal).
    pub inline fn isEqual(self: Decimal128, other: Decimal128) bool {
        return core.d128_isEqual(self.core, other.core);
    }
    /// Key equality (WrapperLayer.md Section 4.2): `true` if the values are equal
    /// under IEEE rules, or if both are NaN. Every member of a cohort (`1.0`,
    /// `1.00`, `100E-2`) and both zeros are key-equal; every NaN, whatever its
    /// sign, payload or signaling bit, is key-equal to every NaN. Unlike
    /// `isEqual`, it is reflexive; it differs from `isEqual` on NaN alone.
    pub fn isKeyEqual(self: Decimal128, other: Decimal128) bool {
        return core.d128_isEqual(self.core, other.core) or (core.d128_isNaN(self.core) and core.d128_isNaN(other.core));
    }
    /// A hash consistent with key equality: every member of a cohort (`1.0`,
    /// `1.00`, `100E-2`) and both zeros hash alike, and every NaN, whatever its sign,
    /// payload or signaling bit, hashes alike. The hash is over the canonical key
    /// (WrapperLayer.md Section 4.2), never over the stored words, and is a fixed
    /// function of the value, the same in every process.
    pub fn hash(self: Decimal128) u64 {
        return core.d128_hash64(self.core);
    }
    /// The `std.HashMap` context for `Decimal128` keys: `hash` and key equality,
    /// so `std.HashMap(Decimal128, V, Decimal128.HashContext, std.hash_map.default_max_load_percentage)`
    /// finds a key by value. (`std.AutoHashMap` would key by the stored bits, so
    /// cohort members and `+0`/`-0` would be distinct keys.)
    pub const HashContext = struct {
        pub fn hash(_: HashContext, x: Decimal128) u64 {
            return x.hash();
        }
        pub fn eql(_: HashContext, a: Decimal128, b: Decimal128) bool {
            return a.isKeyEqual(b);
        }
    };
    /// `true` if `self < other` under IEEE rules (false if either is NaN).
    pub inline fn isLess(self: Decimal128, other: Decimal128) bool {
        return core.d128_isLess(self.core, other.core);
    }
    /// `true` if `self <= other` under IEEE rules (false if either is NaN).
    pub inline fn isLessThanOrEqual(self: Decimal128, other: Decimal128) bool {
        return core.d128_isLessEqual(self.core, other.core);
    }
    /// `true` if either operand is NaN (so the two are not ordered).
    pub inline fn isUnordered(self: Decimal128, other: Decimal128) bool {
        return core.d128_isUnordered(self.core, other.core);
    }
    /// `true` if `self != other` under IEEE rules (`true` if either operand is NaN).
    pub inline fn isNotEqual(self: Decimal128, other: Decimal128) bool {
        return core.d128_isNotEqual(self.core, other.core);
    }
    /// `true` if `self > other` under IEEE rules (false if either is NaN).
    pub inline fn isGreater(self: Decimal128, other: Decimal128) bool {
        return core.d128_isGreater(self.core, other.core);
    }
    /// `true` if `self >= other` under IEEE rules (false if either is NaN).
    pub inline fn isGreaterThanOrEqual(self: Decimal128, other: Decimal128) bool {
        return core.d128_isGreaterEqual(self.core, other.core);
    }
    /// `true` if neither operand is NaN (the two are ordered).
    pub inline fn isOrdered(self: Decimal128, other: Decimal128) bool {
        return core.d128_isOrdered(self.core, other.core);
    }
    /// `true` if `NOT(self > other)`: `self <= other` or the two are unordered.
    pub inline fn isNotGreater(self: Decimal128, other: Decimal128) bool {
        return core.d128_isNotGreater(self.core, other.core);
    }
    /// `true` if `NOT(self < other)`: `self >= other` or the two are unordered.
    pub inline fn isNotLess(self: Decimal128, other: Decimal128) bool {
        return core.d128_isNotLess(self.core, other.core);
    }
    /// `true` if `self > other` or the two are unordered.
    pub inline fn isGreaterUnordered(self: Decimal128, other: Decimal128) bool {
        return core.d128_isGreaterUnordered(self.core, other.core);
    }
    /// `true` if `self < other` or the two are unordered.
    pub inline fn isLessUnordered(self: Decimal128, other: Decimal128) bool {
        return core.d128_isLessUnordered(self.core, other.core);
    }

    // MARK: - Total order (never unordered)

    /// The IEEE 754 total-ordering predicate: a single, reflexive ordering over *all* values
    /// including NaNs, signed zeros, and cohort members. Unlike `<`, this never returns
    /// "unordered".
    pub fn isTotallyOrdered(self: Decimal128, other: Decimal128) bool {
        return core.d128_isTotallyOrdered(self.core, other.core);
    }
    /// The magnitude form of `isTotallyOrdered` (signs ignored).
    pub fn isTotallyOrderedByMagnitude(self: Decimal128, other: Decimal128) bool {
        return core.d128_isTotallyOrderedMag(self.core, other.core);
    }
    /// The IEEE 754 total-ordering comparison: a reflexive ordering over *all* values -- NaNs,
    /// signed zeros, and distinct cohorts included -- so it never returns `unordered`.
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

    /// `true` if this value is finite and lies in `std.math.minInt(i64)...Int64.max` -- the
    /// rounding-independent guarantee that an `i64` conversion under any direction cannot overflow.
    /// This is a *range* test only; it does not check integrality (`3.7` fits). NaN and infinity
    /// are `false`.
    pub fn fitsInt64(self: Decimal128) bool {
        return core.d128_fitsInt64(self.core);
    }
    /// `true` if this value is finite, non-negative in value, and lies in `0...UInt64.max`. `-0`
    /// fits (it converts to `0`); a negative nonzero value does not. Like `fitsInt64`, a range test
    /// only -- it does not check integrality. NaN and infinity are `false`.
    pub fn fitsUInt64(self: Decimal128) bool {
        return core.d128_fitsUInt64(self.core);
    }
    /// Converts the value to `i64` only when it is an *exact integer* in range, returning `null`
    /// otherwise. A fractional part, NaN, infinity, or out-of-range magnitude all yield `null` --
    /// there is no truncation or clamping. To round a fraction, use a directed
    /// `Rounding`/`DecimalContext` form; to test range only, use `fitsInt64`.
    pub fn toInt64Exactly(self: Decimal128) ?i64 {
        if (!core.d128_isEqual(self.core, core.d128_roundToIntegralTowardZero(self.core))) return null;
        if (!core.d128_fitsInt64(self.core)) return null;
        return core.d128_toInt64TowardZero_ctxnull(self.core, null);
    }
    /// Converts the value to `u64` only when it is an *exact integer* in range, returning `null`
    /// otherwise. A fractional part, negative nonzero value, NaN, infinity, or out-of-range
    /// magnitude all yield `null` -- no truncation or clamping. `-0` converts to `0`. To test range
    /// only, use `fitsUInt64`.
    pub fn toUInt64Exactly(self: Decimal128) ?u64 {
        if (!core.d128_isEqual(self.core, core.d128_roundToIntegralTowardZero(self.core))) return null;
        if (!core.d128_fitsUInt64(self.core)) return null;
        return core.d128_toUInt64TowardZero_ctxnull(self.core, null);
    }

    // MARK: - Interchange encodings (BID / DPD)

    /// Decodes a value from its BID128 interchange encoding (128-bit IEEE 754).
    pub fn fromBid128(pattern: u128) Decimal128 {
        return .{ .core = core.d128_from_bid128(.{ .v = pattern }) };
    }
    /// This value's BID128 interchange encoding (128-bit IEEE 754).
    pub fn toBid128(self: Decimal128) u128 {
        return core.d128_to_bid128(self.core).v;
    }
    /// Decodes a value from its DPD128 interchange encoding (128-bit IEEE 754).
    pub fn fromDpd128(pattern: u128) Decimal128 {
        return .{ .core = core.d128_from_dpd128(.{ .v = pattern }) };
    }
    /// This value's DPD128 interchange encoding (128-bit IEEE 754).
    pub fn toDpd128(self: Decimal128) u128 {
        return core.d128_to_dpd128(self.core).v;
    }
    /// Decodes a value from its BID64 interchange encoding (64-bit IEEE 754 decimal64). Every
    /// decimal64 value is a subset of decimal128, so this widening decode is exact -- never
    /// rounding or signaling.
    pub fn fromBid64(pattern: i64) Decimal128 {
        return .{ .core = core.d128_from_bid64(pattern) };
    }
    /// Decodes a value from its DPD64 interchange encoding (64-bit IEEE 754 decimal64). Every
    /// decimal64 value is a subset of decimal128, so this widening decode is exact -- never
    /// rounding or signaling.
    pub fn fromDpd64(pattern: i64) Decimal128 {
        return .{ .core = core.d128_from_dpd64(pattern) };
    }

    // MARK: - Formatting

    /// Renders this value in the given style.
    pub fn string(self: Decimal128, style: DecimalStyle, buf: []u8) []const u8 {
        // Writes into `buf` (>= 64 bytes) and returns the written sub-slice; no allocation.
        const n = core.d128_format(buf, self.core, style.code());
        return buf[0..@intCast(n)];
    }
    /// The GDAS "to-scientific-string" rendering (plain when the adjusted
    /// exponent allows, scientific otherwise) -- the form `BigDecimal.toString`
    /// and Python's `decimal.Decimal` produce.
    pub fn format(self: Decimal128, w: *std.Io.Writer) std.Io.Writer.Error!void {
        // Zig's hook for the `{f}` specifier: the automatic style through a stack
        // buffer, so printing never allocates.
        var buf: [64]u8 = undefined;
        try w.writeAll(self.string(.automatic, &buf));
    }
};

/// Collapse the two directions of a total-order `≤` test to a three-way result.
fn totalThreeWay(leftBelowEqual: bool, rightBelowEqual: bool) DecimalComparison {
    if (leftBelowEqual and rightBelowEqual) return .equal;
    return if (leftBelowEqual) .ascending else .descending;
}

// MARK: - DecimalContext

/// An IEEE 754 arithmetic context: a rounding direction plus an accumulating sink of raised
/// exception flags.
///
/// An operation called on a context (a) rounds by the context's `rounding` and (b) records any IEEE
/// exceptions into `raisedFlags`. Flags accumulate across operations until `clearFlags`.
///
/// A `DecimalContext` is a mutable reference type and is not thread-safe: it is for use within a
/// single task, matching the core's contract. `Decimal128` values themselves are immutable and safe
/// to share; only the flag-tracking context is not. Use one context per task and read `raisedFlags`
/// (a value snapshot) when done.
pub const DecimalContext = struct {
    /// The rounding direction applied to inexact results.
    ///
    /// Setting it preserves any flags already accumulated (the underlying sink is shared across the
    /// rounding change).
    rounding: Rounding,
    /// The package-internal flag sink. Not surfaced: read it through `raisedFlags`.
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

    /// Parses a decimal string the IEEE 754 / GDAS way: an over-precision literal is rounded to 34
    /// digits by this context's `rounding` (raising `inexact`), and a malformed string yields a
    /// quiet NaN with `invalidOperation` raised -- never a trap or `null`. Flags accumulate into
    /// this context.
    ///
    /// Contrast `parse`, which is context-free and reports unparseable input as a failure rather
    /// than a NaN. Use `parseOrNaN` when you want IEEE conversion semantics and flag visibility.
    pub fn parseOrNaN(self: *DecimalContext, text: []const u8) Decimal128 {
        var ctx = self.coreCtx();
        var out: D128 = undefined;
        const ok = core.d128_parse_ctx(&out, text, &ctx);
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

    /// `a * b + c` (fused multiply-add) with a single rounding, flag-tracked through this context.
    /// Matches Python `decimal.Context.fma` / GDAS `fusedMultiplyAdd`.
    pub fn fma(self: *DecimalContext, a: Decimal128, b: Decimal128, c: Decimal128) Decimal128 {
        var ctx = self.coreCtx();
        const r = core.d128_fma_ctx(a.core, b.core, c.core, &ctx);
        self.flags = ctx.flags.*;
        return .{ .core = r };
    }

    /// The square root of `x`, rounded and flag-tracked through this context.
    pub fn squareRoot(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_sqrt_ctx, x);
    }
    /// `e^x`, flag-tracked through this context. Correctly rounded in every rounding direction.
    pub fn exp(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_exp_ctx, x);
    }
    /// `10^x`, flag-tracked through this context. Correctly rounded in every rounding direction.
    pub fn exp10(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_exp10_ctx, x);
    }
    /// `ln x`, flag-tracked through this context. Correctly rounded in every rounding direction.
    pub fn log(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_log_ctx, x);
    }
    /// `log10 x`, flag-tracked through this context. Correctly rounded in every rounding direction.
    pub fn log10(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_log10_ctx, x);
    }
    /// `ln(1 + x)`, flag-tracked through this context. Correctly rounded in every rounding
    /// direction.
    pub fn logp1(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_logp1_ctx, x);
    }
    /// `log2(1 + x)`, flag-tracked through this context. Correctly rounded in every rounding
    /// direction.
    pub fn log2p1(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_log2p1_ctx, x);
    }
    /// `log10(1 + x)`, flag-tracked through this context. Correctly rounded in every rounding
    /// direction.
    pub fn log10p1(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_log10p1_ctx, x);
    }
    /// `e^x - 1`, flag-tracked through this context. Correctly rounded in every rounding direction.
    pub fn expm1(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_expm1_ctx, x);
    }
    /// `10^x - 1`, flag-tracked through this context. Correctly rounded in every rounding
    /// direction.
    pub fn exp10m1(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_exp10m1_ctx, x);
    }
    /// `2^x`, flag-tracked through this context. Correctly rounded in every rounding direction.
    pub fn exp2(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_exp2_ctx, x);
    }
    /// `2^x - 1`, flag-tracked through this context. Correctly rounded in every rounding
    /// direction.
    pub fn exp2m1(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_exp2m1_ctx, x);
    }
    /// `log2 x`, flag-tracked through this context. Correctly rounded in every rounding
    /// direction.
    pub fn log2(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_log2_ctx, x);
    }
    /// `1/sqrt(x)` (IEEE 754 `rSqrt`), flag-tracked through this context. Correctly rounded in
    /// every rounding direction.
    pub fn rSqrt(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_rSqrt_ctx, x);
    }
    /// `sqrt(x^2 + y^2)` (IEEE 754 `hypot`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn hypot(self: *DecimalContext, x: Decimal128, y: Decimal128) Decimal128 {
        return self.run2(core.d128_hypot_ctx, x, y);
    }
    /// `sinh x`, the hyperbolic sine (IEEE 754 `sinh`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn sinh(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_sinh_ctx, x);
    }
    /// `cosh x`, the hyperbolic cosine (IEEE 754 `cosh`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn cosh(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_cosh_ctx, x);
    }
    /// `tanh x`, the hyperbolic tangent (IEEE 754 `tanh`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn tanh(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_tanh_ctx, x);
    }
    /// `asinh x`, the inverse hyperbolic sine (IEEE 754 `asinh`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn asinh(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_asinh_ctx, x);
    }
    /// `acosh x`, the inverse hyperbolic cosine (IEEE 754 `acosh`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn acosh(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_acosh_ctx, x);
    }
    /// `atanh x`, the inverse hyperbolic tangent (IEEE 754 `atanh`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn atanh(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_atanh_ctx, x);
    }
    /// `sin x`, the sine of x (x in radians) (IEEE 754 `sin`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn sin(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_sin_ctx, x);
    }
    /// `cos x`, the cosine of x (x in radians) (IEEE 754 `cos`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn cos(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_cos_ctx, x);
    }
    /// `tan x`, the tangent of x (x in radians) (IEEE 754 `tan`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn tan(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_tan_ctx, x);
    }
    /// `sinPi(x)` = `sin pi x`, the sine of pi times x (IEEE 754 `sinPi`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn sinPi(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_sinPi_ctx, x);
    }
    /// `cosPi(x)` = `cos pi x`, the cosine of pi times x (IEEE 754 `cosPi`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn cosPi(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_cosPi_ctx, x);
    }
    /// `tanPi(x)` = `tan pi x`, the tangent of pi times x (IEEE 754 `tanPi`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn tanPi(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_tanPi_ctx, x);
    }
    /// `asin x`, the arcsine of x in radians (IEEE 754 `asin`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn asin(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_asin_ctx, x);
    }
    /// `acos x`, the arccosine of x in radians (IEEE 754 `acos`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn acos(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_acos_ctx, x);
    }
    /// `atan x`, the arctangent of x in radians (IEEE 754 `atan`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn atan(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_atan_ctx, x);
    }
    /// `asinPi(x)` = `asin(x) / pi`, the arcsine of x in half-revolutions (IEEE 754 `asinPi`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn asinPi(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_asinPi_ctx, x);
    }
    /// `acosPi(x)` = `acos(x) / pi`, the arccosine of x in half-revolutions (IEEE 754 `acosPi`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn acosPi(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_acosPi_ctx, x);
    }
    /// `atanPi(x)` = `atan(x) / pi`, the arctangent of x in half-revolutions (IEEE 754 `atanPi`), flag-tracked through this context. Correctly
    /// rounded in every rounding direction.
    pub fn atanPi(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_atanPi_ctx, x);
    }
    /// `atan2(y, x)`, the angle of the point (x, y) in radians (IEEE 754 `atan2`), flag-tracked
    /// through this context. y comes first. Correctly rounded in every rounding direction.
    pub fn atan2(self: *DecimalContext, y: Decimal128, x: Decimal128) Decimal128 {
        return self.run2(core.d128_atan2_ctx, y, x);
    }
    /// `atan2Pi(y, x)`, the angle of the point (x, y) in half-revolutions (IEEE 754 `atan2Pi`), flag-tracked
    /// through this context. y comes first. Correctly rounded in every rounding direction.
    pub fn atan2Pi(self: *DecimalContext, y: Decimal128, x: Decimal128) Decimal128 {
        return self.run2(core.d128_atan2Pi_ctx, y, x);
    }
    /// `x^2` (`x * x`), rounded and flag-tracked through this context.
    pub fn square(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_square_ctx, x);
    }
    /// `x^exponent` for a decimal power `exponent` (IEEE 754 `pow`), flag-tracked. Correctly
    /// rounded in every rounding direction.
    pub fn pow(self: *DecimalContext, x: Decimal128, exponent: Decimal128) Decimal128 {
        return self.run2(core.d128_pow_ctx, x, exponent);
    }
    /// `x^exponent` as `exp(exponent * log(x))` (IEEE 754 `powr`), flag-tracked. Correctly
    /// rounded in every rounding direction.
    pub fn powr(self: *DecimalContext, x: Decimal128, exponent: Decimal128) Decimal128 {
        return self.run2(core.d128_powr_ctx, x, exponent);
    }
    /// `x^n` for an integer power `n` (IEEE 754 `pown`), flag-tracked. Correctly rounded in every
    /// rounding direction.
    pub fn pown(self: *DecimalContext, x: Decimal128, n: i64) Decimal128 {
        return self.run1i(core.d128_pown_ctx, x, n);
    }
    /// The `n`th root of `x` (IEEE 754 `rootn`), flag-tracked. Correctly rounded in every rounding
    /// direction.
    pub fn rootn(self: *DecimalContext, x: Decimal128, n: i64) Decimal128 {
        return self.run1i(core.d128_rootn_ctx, x, n);
    }
    /// `(1 + x)^n` (IEEE 754 `compound`), flag-tracked.
    pub fn compound(self: *DecimalContext, x: Decimal128, n: i64) Decimal128 {
        return self.run1i(core.d128_compound_ctx, x, n);
    }

    /// `x` rounded to an integral by this context's direction, recording `inexact` into the context
    /// if rounding discarded a fraction.
    pub fn roundToIntegral(self: *DecimalContext, x: Decimal128) Decimal128 {
        return self.run1(core.d128_roundToIntegralSignalInexact, x);
    }

    /// The remainder of `a / b` with the quotient truncated toward zero, flag-tracked (e.g.
    /// `invalidOperation` for a zero divisor).
    pub fn remainderTrunc(self: *DecimalContext, a: Decimal128, b: Decimal128) Decimal128 {
        return self.run2(core.d128_remainderTrunc_ctx, a, b);
    }
    /// The IEEE 754 remainder of `a / b` (quotient to nearest, ties to even), flag-tracked.
    pub fn remainderNear(self: *DecimalContext, a: Decimal128, b: Decimal128) Decimal128 {
        return self.run2(core.d128_remainderNear_ctx, a, b);
    }
    /// The integer part of `a / b`, truncated toward zero (IEEE 754 `divideInteger`), flag-tracked.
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

    /// The lesser of `x` and `y`; NaN if either is NaN. Flag-tracked (a signaling NaN raises
    /// `invalidOperation`).
    pub fn minimum(self: *DecimalContext, x: Decimal128, y: Decimal128) Decimal128 {
        return self.run2(core.d128_minimum_ctx, x, y);
    }
    /// The greater of `x` and `y`; NaN if either is NaN. Flag-tracked.
    pub fn maximum(self: *DecimalContext, x: Decimal128, y: Decimal128) Decimal128 {
        return self.run2(core.d128_maximum_ctx, x, y);
    }
    /// The lesser-magnitude operand; NaN if either is NaN. Flag-tracked.
    pub fn minimumMagnitude(self: *DecimalContext, x: Decimal128, y: Decimal128) Decimal128 {
        return self.run2(core.d128_minimumMagnitude_ctx, x, y);
    }
    /// The greater-magnitude operand; NaN if either is NaN. Flag-tracked.
    pub fn maximumMagnitude(self: *DecimalContext, x: Decimal128, y: Decimal128) Decimal128 {
        return self.run2(core.d128_maximumMagnitude_ctx, x, y);
    }

    /// The adjusted (scientific) exponent of `x` as a `Decimal128` (IEEE 754 `logB`), flag-tracked
    /// (`divisionByZero` for a zero operand, `invalidOperation` for a signaling NaN).
    pub fn logB(self: *DecimalContext, x: Decimal128) Decimal128 {
        var ctx = self.coreCtx();
        const r = core.d128_logB_ctxnull(x.core, &ctx);
        self.flags = ctx.flags.*;
        return .{ .core = r };
    }

    /// `x` re-expressed to share `other`'s quantum (IEEE `quantize`), flag-tracked through this
    /// context.
    pub fn quantized(self: *DecimalContext, x: Decimal128, other: Decimal128) Decimal128 {
        return self.run2(core.d128_quantize_ctx, x, other);
    }
    /// `n * 10^qExp`, with `n` the signed coefficient and `qExp` the quantum exponent, as
    /// `Decimal128.fromIntQExp` does. A `qExp` outside -6176..6111 is `scaled` of `n`: rounded by
    /// this context's direction, with `overflow`, `underflow` and `inexact` recorded into this
    /// context as `scaled` records them. In range nothing is recorded.
    pub fn fromIntQExp(self: *DecimalContext, n: i64, qExp: i64) Decimal128 {
        var ctx = self.coreCtx();
        const r = core.d128_fromInt64QExp_ctxnull(n, qExp, &ctx);
        self.flags = ctx.flags.*;
        return .{ .core = r };
    }
    /// `x` multiplied by `10^n` (IEEE `scaleB`), flag-tracked through this context.
    pub fn scaled(self: *DecimalContext, x: Decimal128, n: i64) Decimal128 {
        var ctx = self.coreCtx();
        const r = core.d128_scaleB_ctxnull(x.core, n, &ctx);
        self.flags = ctx.flags.*;
        return .{ .core = r };
    }
    /// `x`'s quantum exponent `q` (its quantum is `1 * 10^q`). NaN/infinite operands raise
    /// `invalidOperation` into this context and return an unspecified sentinel.
    pub fn quantumExponent(self: *DecimalContext, x: Decimal128) i64 {
        var ctx = self.coreCtx();
        const r = core.d128_quantumInt_ctxnull(x.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// `x` with trailing zeros stripped (IEEE `stripTrailingZeros`), flag-tracked through this
    /// context.
    pub fn strippingTrailingZeros(self: *DecimalContext, x: Decimal128) Decimal128 {
        var ctx = self.coreCtx();
        const r = core.d128_stripTrailingZeros_ctx(x.core, 99, &ctx);
        self.flags = ctx.flags.*;
        return .{ .core = r };
    }

    /// The quiet IEEE 754 comparison of `a` to `b`, recording any raised flag (`invalidOperation`
    /// on a signaling-NaN operand) into this context. NaN operands yield `unordered`.
    pub fn comparePartial(self: *DecimalContext, a: Decimal128, b: Decimal128) DecimalComparison {
        var ctx = self.coreCtx();
        const code = core.d128_cmp754Quiet_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return DecimalComparison.fromCode(code);
    }
    /// The signaling IEEE 754 comparison of `a` to `b`: *any* NaN operand (quiet or signaling)
    /// raises `invalidOperation` into this context. Returns `unordered` for NaN.
    pub fn comparePartialSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) DecimalComparison {
        var ctx = self.coreCtx();
        const code = core.d128_cmp754Signaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return DecimalComparison.fromCode(code);
    }
    /// `true` if `a == b`; any NaN operand raises `invalidOperation` into this context.
    pub fn isEqualSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isEqualSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// `true` if `a != b`; any NaN operand raises `invalidOperation` into this context.
    pub fn isNotEqualSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isNotEqualSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// `true` if `a < b`; any NaN operand raises `invalidOperation` into this context.
    pub fn isLessSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isLessSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// `true` if `a <= b`; any NaN operand raises `invalidOperation` into this context.
    pub fn isLessThanOrEqualSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isLessEqualSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// `true` if `a > b`; any NaN operand raises `invalidOperation` into this context.
    pub fn isGreaterSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isGreaterSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// `true` if `a >= b`; any NaN operand raises `invalidOperation` into this context.
    pub fn isGreaterThanOrEqualSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isGreaterEqualSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// `true` if either operand is NaN; any NaN operand raises `invalidOperation` into this
    /// context.
    pub fn isUnorderedSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isUnorderedSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// `true` if neither operand is NaN; any NaN operand raises `invalidOperation` into this
    /// context.
    pub fn isOrderedSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isOrderedSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// `true` if NOT(`a > b`); any NaN operand raises `invalidOperation` into this context.
    pub fn isNotGreaterSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isNotGreaterSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// `true` if NOT(`a < b`); any NaN operand raises `invalidOperation` into this context.
    pub fn isNotLessSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isNotLessSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// `true` if `a > b` or unordered; any NaN operand raises `invalidOperation` into this context.
    pub fn isGreaterUnorderedSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isGreaterUnorderedSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }
    /// `true` if `a < b` or unordered; any NaN operand raises `invalidOperation` into this context.
    pub fn isLessUnorderedSignaling(self: *DecimalContext, a: Decimal128, b: Decimal128) bool {
        var ctx = self.coreCtx();
        const r = core.d128_isLessUnorderedSignaling_ctx(a.core, b.core, &ctx);
        self.flags = ctx.flags.*;
        return r;
    }

    /// Converts `x` to `i64`, discarding any fraction by this context's `rounding`. Raises
    /// `invalidOperation` into the context for a NaN/infinite/out-of-range operand; does not raise
    /// `inexact` for a discarded fraction -- use `toInt64SignalingInexact` for that.
    pub fn toInt64(self: *DecimalContext, x: Decimal128) i64 {
        var ctx = self.coreCtx();
        const r = switch (self.rounding) {
            .tiesToEven => core.d128_toInt64TiesToEven_ctxnull(x.core, &ctx),
            .tiesToAway => core.d128_toInt64TiesToAway_ctxnull(x.core, &ctx),
            .towardZero => core.d128_toInt64TowardZero_ctxnull(x.core, &ctx),
            .towardPositive => core.d128_toInt64TowardPositive_ctxnull(x.core, &ctx),
            .towardNegative => core.d128_toInt64TowardNegative_ctxnull(x.core, &ctx),
            .awayFromZero, .round05Up => core.d128_toInt64_rnd_ctxnull(x.core, self.rounding.coreRound(), &ctx),
        };
        self.flags = ctx.flags.*;
        return r;
    }
    /// Like `toInt64`, but additionally raises `inexact` into the context when a fractional part is
    /// discarded (IEEE convertToIntegerExact).
    pub fn toInt64SignalingInexact(self: *DecimalContext, x: Decimal128) i64 {
        var ctx = self.coreCtx();
        const r = switch (self.rounding) {
            .tiesToEven => core.d128_toInt64TiesToEvenSignalInexact_ctxnull(x.core, &ctx),
            .tiesToAway => core.d128_toInt64TiesToAwaySignalInexact_ctxnull(x.core, &ctx),
            .towardZero => core.d128_toInt64TowardZeroSignalInexact_ctxnull(x.core, &ctx),
            .towardPositive => core.d128_toInt64TowardPositiveSignalInexact_ctxnull(x.core, &ctx),
            .towardNegative => core.d128_toInt64TowardNegativeSignalInexact_ctxnull(x.core, &ctx),
            .awayFromZero, .round05Up => core.d128_toInt64SignalInexact_rnd_ctxnull(x.core, self.rounding.coreRound(), &ctx),
        };
        self.flags = ctx.flags.*;
        return r;
    }

    /// Converts `x` to `u64`, discarding any fraction by this context's `rounding`. Raises
    /// `invalidOperation` into the context for a NaN/infinite/negative/out-of-range operand; does
    /// not raise `inexact` for a discarded fraction -- use `toUInt64SignalingInexact` for that.
    pub fn toUInt64(self: *DecimalContext, x: Decimal128) u64 {
        var ctx = self.coreCtx();
        const r = switch (self.rounding) {
            .tiesToEven => core.d128_toUInt64TiesToEven_ctxnull(x.core, &ctx),
            .tiesToAway => core.d128_toUInt64TiesToAway_ctxnull(x.core, &ctx),
            .towardZero => core.d128_toUInt64TowardZero_ctxnull(x.core, &ctx),
            .towardPositive => core.d128_toUInt64TowardPositive_ctxnull(x.core, &ctx),
            .towardNegative => core.d128_toUInt64TowardNegative_ctxnull(x.core, &ctx),
            .awayFromZero, .round05Up => core.d128_toUInt64_rnd_ctxnull(x.core, self.rounding.coreRound(), &ctx),
        };
        self.flags = ctx.flags.*;
        return r;
    }
    /// Like `toUInt64`, but additionally raises `inexact` into the context when a fractional part
    /// is discarded (IEEE convertToIntegerExact).
    pub fn toUInt64SignalingInexact(self: *DecimalContext, x: Decimal128) u64 {
        var ctx = self.coreCtx();
        const r = switch (self.rounding) {
            .tiesToEven => core.d128_toUInt64TiesToEvenSignalInexact_ctxnull(x.core, &ctx),
            .tiesToAway => core.d128_toUInt64TiesToAwaySignalInexact_ctxnull(x.core, &ctx),
            .towardZero => core.d128_toUInt64TowardZeroSignalInexact_ctxnull(x.core, &ctx),
            .towardPositive => core.d128_toUInt64TowardPositiveSignalInexact_ctxnull(x.core, &ctx),
            .towardNegative => core.d128_toUInt64TowardNegativeSignalInexact_ctxnull(x.core, &ctx),
            .awayFromZero, .round05Up => core.d128_toUInt64SignalInexact_rnd_ctxnull(x.core, self.rounding.coreRound(), &ctx),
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
