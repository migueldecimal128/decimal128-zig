// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! A small multiple-precision binary floating-point arithmetic, and the correctly rounded
//! evaluation built on it: a port of decimal128-c's MultiPrecisionElementary.c, itself a
//! port of Go's math/decimal (internal/decimal mp.go and elementary.go), so that exp, log,
//! log10, rootn, pow, pown and compound give Go's results bit for bit. exp10, ln(1 + x),
//! log2(1 + x), log10(1 + x), e^x - 1 and 10^x - 1, which Go did not have when this was
//! ported, use the same evaluation; exp2, log2 and 2^x - 1 are ported from Go's later
//! expBaseDec, log2Dec and expm1Dec.
//!
//! Every operation takes its precision n, in 64-bit words, and truncates its result toward
//! zero to n words. An evaluation computes its value at 3 words, takes 37 digits (the
//! format's 34 and 3 more), and redoes it at twice the precision if an error of the
//! evaluation could change those digits (Ziv's strategy).
//!
//! Function by function it follows the C, so that its results are the C's; each function's
//! comment gives the Go name it ports. In Zig: Go's slices are a pointer and a length
//! (MultiWordFloat); C's UnsignedInt128 is u128; the unsigned arithmetic wraps (+%, -%, *%)
//! wherever C's does, and every mixed shift, bitwise and arithmetic expression is
//! parenthesized as C groups it. C's int is i64 here, and its divisions and remainders of
//! signed values truncate toward zero (@divTrunc, @rem), as C's do. The words of an
//! evaluation come from a store as in C, but the store starts small, on the stack
//! (SMALL_STORE_WORDS), and moves to the heap when a pass needs more (see WordArena).

const dpw = @import("../primitive/div_pow10_word_reciprocal.zig"); // udiv128_pow10, udiv128by64_pow10
const mgr = @import("../primitive/reciprocal_div_mg.zig"); // vReciprocal_64_64_mgNewton
const std = @import("std");
const ft = @import("finalize_tte.zig"); // mul64, add64, sub64, p10lo, p10hi, pow10_64
const tables = @import("../primitive/elementary_tables.zig");
const d = @import("d128.zig");
const D128 = d.D128;
const finalize = @import("finalize.zig");
const residue = @import("../primitive/residue.zig");
const U128 = @import("../primitive/u128.zig").U128;
const Round = @import("round.zig").Round;
const Context = @import("context.zig").Context;

// MARK: - Unpacked decimals

/// The kinds of an UnpackedDecimal, as Go's bid.Kind.
pub const UnpackedKind = enum { finite, infinity, nan };

/// An unpacked decimal (Go's dec): a finite one is (-1)^negative * coefficient *
/// 10^exponent.
pub const UnpackedDecimal = struct {
    kind: UnpackedKind = .finite,
    negative: bool = false,
    coefficient: u128 = 0,
    exponent: i64 = 0,
};

/// A value to be rounded (Go's result): for a finite one, (-1)^negative * (coefficient +
/// f) * 10^exponent, with f zero unless sticky is set, and then strictly between 0 and 1.
pub const UnroundedResult = struct {
    value: UnpackedDecimal,
    sticky: bool,
};

// MARK: - Words

inline fn idx(i: i64) usize {
    return @intCast(i);
}

/// shiftRightOrZero is Go's shr: 0 for a shift by 64 or more.
inline fn shiftRightOrZero(x: u64, s: u64) u64 {
    return if (s >= 64) 0 else x >> @intCast(s);
}
/// leadingZeros64 is Go's lz64.
inline fn leadingZeros64(x: u64) i64 {
    return @clz(x);
}
/// bitLength64 is Go's len64.
inline fn bitLength64(x: u64) i64 {
    return 64 - @as(i64, @clz(x));
}
inline fn shl(x: u64, s: i64) u64 {
    return x << @intCast(s);
}
inline fn shr(x: u64, s: i64) u64 {
    return x >> @intCast(s);
}

/// divide128By64 is Go's bits.Div64, for hi < d: the quotient and the remainder.
inline fn divide128By64(hi: u64, lo: u64, dv: u64) struct { q: u64, r: u64 } {
    const q: u64 = @intCast(((@as(u128, hi) << 64) | lo) / dv);
    return .{ .q = q, .r = lo -% (q *% dv) };
}

const pow10_64 = ft.pow10_64; // 10^k, k in [0, 19]

// MARK: - Multi-word floats (Go's mpf) and the arena

/// A MultiWordFloat (Go's mpf) is the number (-1)^negative * words * 2^binaryExponent,
/// where words is the integer whose wordCount words, least significant first, are at
/// words. A nonzero MultiWordFloat returned by a function here is normalized: the top bit
/// of its last word is set. wordCount 0 is zero (Go's nil slice), and its words are never
/// read. The functions here never write the words of an operand, so the constant tables
/// can be operands.
const MultiWordFloat = struct {
    words: [*]const u64,
    wordCount: i64,
    binaryExponent: i64,
    negative: bool,
};

const NO_WORDS = [1]u64{0};
const ZERO_FLOAT = MultiWordFloat{ .words = &NO_WORDS, .wordCount = 0, .binaryExponent = 0, .negative = false };

/// binaryExponentAbove (Go's top) returns the exponent of the power of two just above |x|.
inline fn binaryExponentAbove(x: MultiWordFloat) i64 {
    return x.binaryExponent + 64 * x.wordCount;
}

/// The store of an evaluation in C: Go's first evaluation, at 3 words, uses up to 53 words
/// of it and a second, at 6, up to 101; each doubling about doubles that. An evaluation
/// runs at n words only if STORE_WORDS_PER_PRECISION_WORD * n + STORE_SLACK_WORDS fit,
/// which allows 3, 6, ..., 96 words: beyond Go's first two attempts (one value in 2^24
/// needs a second) by four doublings.
const EVALUATION_STORE_WORDS: i64 = 4096;
const STORE_WORDS_PER_PRECISION_WORD: i64 = 24;
const STORE_SLACK_WORDS: i64 = 128;

/// The store an evaluation starts in, on the stack: every pass over the test inputs needs
/// at most 78 words (at 3 and 6 words of precision). A pass that needs more moves the
/// arena to a full store of EVALUATION_STORE_WORDS on the heap (see WordArena).
pub const SMALL_STORE_WORDS: i64 = 128;

/// The words of one evaluation (Go's arena). A request the small store has no room for
/// moves the arena to the full store, allocated then: the words already handed out stay
/// where they are, and the ones handed out from then on come from the full store at the
/// same places, so no word in use is handed out again and the pass goes on to C's value.
/// overflowed is set when a request does not fit the full store (or the full store cannot
/// be allocated): the words handed out are then the store's first ones again, as in C, so
/// that nothing is written outside it, and the evaluation's value is not used
/// (evaluateWithRisingPrecision sizes its precisions to the full store; this is the
/// backstop).
const WordArena = struct {
    words: [*]u64,
    used: i64,
    capacity: i64,
    overflowed: bool = false,
    spills: bool = false, // the small store of an evaluation: moves to the full store
    fullStore: ?[]u64 = null, // allocated when it moves; the evaluation frees it
};

/// arenaTakeWords is Go's arenaWords.
inline fn arenaTakeWords(a: *WordArena, k: i64) [*]u64 {
    if (a.used + k > a.capacity) {
        return arenaTakeWordsBeyond(a, k);
    }
    const w = a.words + idx(a.used);
    a.used += k;
    return w;
}

/// arenaTakeWordsBeyond answers a request the store has no room for (see WordArena).
noinline fn arenaTakeWordsBeyond(a: *WordArena, k: i64) [*]u64 {
    if (a.spills and a.fullStore == null) {
        if (std.heap.page_allocator.alloc(u64, idx(EVALUATION_STORE_WORDS))) |store| {
            a.fullStore = store;
            a.words = store.ptr;
            a.capacity = EVALUATION_STORE_WORDS;
            if (a.used + k <= a.capacity) {
                const w = a.words + idx(a.used);
                a.used += k;
                return w;
            }
        } else |_| {}
    }
    a.overflowed = true;
    return a.words; // k is far below capacity: see evaluateWithRisingPrecision
}

/// copyWords copies k words from s to dst, ascending, so dst may overlap s from below. Up
/// to six words are stored one by one: a library memmove costs more than the copy at the
/// sizes these evaluations use (3 to 6 words at the first precision).
inline fn copyWords(dst: [*]u64, s: [*]const u64, k: i64) void {
    if (k > 6) {
        var i: usize = 0;
        while (i < idx(k)) : (i += 1) dst[i] = s[i];
        return;
    }
    if (k > 0) dst[0] = s[0];
    if (k > 1) dst[1] = s[1];
    if (k > 2) dst[2] = s[2];
    if (k > 3) dst[3] = s[3];
    if (k > 4) dst[4] = s[4];
    if (k > 5) dst[5] = s[5];
}

/// zeroWords sets k words at dst to 0, storing up to six one by one, as copyWords does.
inline fn zeroWords(dst: [*]u64, k: i64) void {
    if (k > 6) {
        @memset(dst[0..idx(k)], 0);
        return;
    }
    if (k > 0) dst[0] = 0;
    if (k > 1) dst[1] = 0;
    if (k > 2) dst[2] = 0;
    if (k > 3) dst[3] = 0;
    if (k > 4) dst[4] = 0;
    if (k > 5) dst[5] = 0;
}

/// arenaTakeZeroedWords is Go's arenaZeros.
inline fn arenaTakeZeroedWords(a: *WordArena, k: i64) [*]u64 {
    const w = arenaTakeWords(a, k);
    zeroWords(w, k);
    return w;
}

/// arenaCurrentMark is Go's arenaMark.
inline fn arenaCurrentMark(a: *WordArena) i64 {
    return a.used;
}
/// arenaReleaseToMark is Go's arenaRelease.
inline fn arenaReleaseToMark(a: *WordArena, m: i64) void {
    a.used = m;
}

/// arenaReleaseKeeping (Go's ret) gives back the words handed out since m, and returns x
/// in words of its own (x may be among those given back).
fn arenaReleaseKeeping(a: *WordArena, m: i64, x: MultiWordFloat) MultiWordFloat {
    arenaReleaseToMark(a, m);
    if (x.wordCount == 0) {
        return x;
    }
    const w = arenaTakeWords(a, x.wordCount);
    copyWords(w, x.words, x.wordCount); // w is at or below x.words, or in another store
    var r = x;
    r.words = w;
    return r;
}

/// copyIntoSlot (Go's mpKeep) copies x, of at most the slot's words, into slot.
inline fn copyIntoSlot(slot: [*]u64, x: MultiWordFloat) MultiWordFloat {
    if (x.wordCount == 0) {
        return x;
    }
    copyWords(slot, x.words, x.wordCount);
    var r = x;
    r.words = slot;
    return r;
}

/// normalizeIntoWords (Go's mpNormTo) sets m (n words), which must not overlap w, to the
/// first n words of the integer w (l words), and returns (-1)^neg * w * 2^exp truncated
/// to them.
fn normalizeIntoWords(m: [*]u64, n: i64, w: [*]const u64, lIn: i64, exp: i64, neg: bool) MultiWordFloat {
    var l = lIn;
    while (l > 0 and w[idx(l - 1)] == 0) {
        l -= 1;
    }
    if (l == 0) {
        return ZERO_FLOAT;
    }
    const lz = leadingZeros64(w[idx(l - 1)]);
    const dd = l - n;
    if (dd >= 0) {
        const s = w + idx(dd);
        if (lz == 0) {
            copyWords(m, s, n);
        } else {
            var lo: u64 = if (dd > 0) w[idx(dd - 1)] else 0;
            var i: usize = 0;
            while (i < idx(n)) : (i += 1) {
                const hi = s[i];
                m[i] = shl(hi, lz) | shr(lo, 64 - lz);
                lo = hi;
            }
        }
        return .{ .words = m, .wordCount = n, .binaryExponent = exp + 64 * dd - lz, .negative = neg };
    }
    var i = n - 1;
    while (i >= 0) : (i -= 1) {
        const j = l - n + i;
        var hi: u64 = 0;
        var lo: u64 = 0;
        if (j >= 0) {
            hi = w[idx(j)];
        }
        if (j >= 1) {
            lo = w[idx(j - 1)];
        }
        m[idx(i)] = shl(hi, lz);
        if (lz != 0) {
            m[idx(i)] |= shr(lo, 64 - lz);
        }
    }
    return .{ .words = m, .wordCount = n, .binaryExponent = exp + 64 * (l - n) - lz, .negative = neg };
}

/// oneIntoWords sets m (n words) to 1 and returns it: normalizeIntoWords(m, n, {1}, 1, 0,
/// false), the C's way of making 1 in a slot.
inline fn oneIntoWords(m: [*]u64, n: i64) MultiWordFloat {
    zeroWords(m, n - 1);
    m[idx(n - 1)] = @as(u64, 1) << 63;
    return .{ .words = m, .wordCount = n, .binaryExponent = 64 * (1 - n) - 63, .negative = false };
}

/// normalizeInArena is Go's mpNorm.
inline fn normalizeInArena(a: *WordArena, n: i64, x: MultiWordFloat) MultiWordFloat {
    return normalizeIntoWords(arenaTakeWords(a, n), n, x.words, x.wordCount, x.binaryExponent, x.negative);
}

/// floatFromWord is Go's mpWord.
fn floatFromWord(a: *WordArena, n: i64, w: u64) MultiWordFloat {
    if (w == 0) {
        return ZERO_FLOAT;
    }
    const m = arenaTakeZeroedWords(a, n);
    const lz = leadingZeros64(w);
    m[idx(n - 1)] = shl(w, lz);
    return .{ .words = m, .wordCount = n, .binaryExponent = 64 * (1 - n) - lz, .negative = false };
}

/// floatFromUnsigned128 is Go's mpInt.
fn floatFromUnsigned128(a: *WordArena, n: i64, c: u128) MultiWordFloat {
    var hi: u64 = @truncate(c >> 64);
    var lo: u64 = @truncate(c);
    if (hi == 0) {
        return floatFromWord(a, n, lo);
    }
    const m = arenaTakeZeroedWords(a, n);
    const lz = leadingZeros64(hi);
    if (lz != 0) {
        hi = shl(hi, lz) | shr(lo, 64 - lz);
        lo = shl(lo, lz);
    }
    m[idx(n - 1)] = hi;
    if (n >= 2) {
        m[idx(n - 2)] = lo;
    }
    return .{ .words = m, .wordCount = n, .binaryExponent = 64 * (2 - n) - lz, .negative = false };
}

/// negateFloat is Go's mpNeg.
inline fn negateFloat(x: MultiWordFloat) MultiWordFloat {
    var r = x;
    r.negative = !x.negative;
    return r;
}

/// scaleByPowerOfTwo is Go's mpShift.
inline fn scaleByPowerOfTwo(x: MultiWordFloat, k: i64) MultiWordFloat {
    var r = x;
    if (x.wordCount != 0) {
        r.binaryExponent += k;
    }
    return r;
}

// MARK: - Three words

/// topThreeWordsOfProduct (Go's top3) sets z to the first 192 bits of w, the product of
/// two three-word numbers whose top bits are set, and returns how far it shifted them up.
inline fn topThreeWordsOfProduct(z: [*]u64, w: *const [6]u64) i64 {
    const s: u64 = ~w[5] >> 63;
    const s6: u6 = @intCast(s);
    z[0] = (w[3] << s6) | shiftRightOrZero(w[2], 64 - s);
    z[1] = (w[4] << s6) | shiftRightOrZero(w[3], 64 - s);
    z[2] = (w[5] << s6) | shiftRightOrZero(w[4], 64 - s);
    return @intCast(s);
}

/// multiplyThreeWords is Go's mulWords3.
fn multiplyThreeWords(w: *[6]u64, x: [*]const u64, y: [*]const u64) void {
    var p0 = ft.mul64(x[0], y[0]);
    var p1 = ft.mul64(x[0], y[1]);
    var p2 = ft.mul64(x[0], y[2]);
    const w0 = p0.lo;
    var s = ft.add64(p1.lo, p0.hi, 0);
    var w1 = s.v;
    s = ft.add64(p2.lo, p1.hi, s.c);
    var w2 = s.v;
    var w3 = p2.hi +% s.c;

    p0 = ft.mul64(x[1], y[0]);
    p1 = ft.mul64(x[1], y[1]);
    p2 = ft.mul64(x[1], y[2]);
    s = ft.add64(w1, p0.lo, 0);
    w1 = s.v;
    s = ft.add64(w2, p1.lo, s.c);
    w2 = s.v;
    s = ft.add64(w3, p2.lo, s.c);
    w3 = s.v;
    var w4 = s.c;
    s = ft.add64(w2, p0.hi, 0);
    w2 = s.v;
    s = ft.add64(w3, p1.hi, s.c);
    w3 = s.v;
    w4 +%= p2.hi +% s.c;

    p0 = ft.mul64(x[2], y[0]);
    p1 = ft.mul64(x[2], y[1]);
    p2 = ft.mul64(x[2], y[2]);
    s = ft.add64(w2, p0.lo, 0);
    w2 = s.v;
    s = ft.add64(w3, p1.lo, s.c);
    w3 = s.v;
    s = ft.add64(w4, p2.lo, s.c);
    w4 = s.v;
    var w5 = s.c;
    s = ft.add64(w3, p0.hi, 0);
    w3 = s.v;
    s = ft.add64(w4, p1.hi, s.c);
    w4 = s.v;
    w5 +%= p2.hi +% s.c;

    w[0] = w0;
    w[1] = w1;
    w[2] = w2;
    w[3] = w3;
    w[4] = w4;
    w[5] = w5;
}

/// squareThreeWords is Go's sqrWords3.
fn squareThreeWords(w: *[6]u64, x: [*]const u64) void {
    const p01 = ft.mul64(x[0], x[1]);
    const p02 = ft.mul64(x[0], x[2]);
    const p12 = ft.mul64(x[1], x[2]);
    const c1 = p01.lo;
    var s = ft.add64(p01.hi, p02.lo, 0);
    const c2 = s.v;
    s = ft.add64(p02.hi, p12.lo, s.c);
    const c3 = s.v;
    const c4 = p12.hi +% s.c;

    const p0 = ft.mul64(x[0], x[0]);
    const p1 = ft.mul64(x[1], x[1]);
    const p2 = ft.mul64(x[2], x[2]);
    s = ft.add64(c1 << 1, p0.hi, 0);
    const w1 = s.v;
    s = ft.add64((c2 << 1) | (c1 >> 63), p1.lo, s.c);
    const w2 = s.v;
    s = ft.add64((c3 << 1) | (c2 >> 63), p1.hi, s.c);
    const w3 = s.v;
    s = ft.add64((c4 << 1) | (c3 >> 63), p2.lo, s.c);
    const w4 = s.v;
    const w5 = (c4 >> 63) +% p2.hi +% s.c;

    w[0] = p0.lo;
    w[1] = w1;
    w[2] = w2;
    w[3] = w3;
    w[4] = w4;
    w[5] = w5;
}

/// powerOfThreeWords (Go's powWords3) sets r to b^u for u >= 1, b the three-word number
/// b * 2^bexp with its top bit set, and returns r's exponent.
fn powerOfThreeWords(r: *[3]u64, b: [*]const u64, bexp: i64, u: u64) i64 {
    r[0] = b[0];
    r[1] = b[1];
    r[2] = b[2];
    var exp = bexp;
    var w: [6]u64 = undefined;
    var i = bitLength64(u) - 2;
    while (i >= 0) : (i -= 1) {
        squareThreeWords(&w, r);
        exp = 2 * exp + 3 * 64 - topThreeWordsOfProduct(r, &w);
        if (((u >> @intCast(i)) & 1) != 0) {
            multiplyThreeWords(&w, r, b);
            exp += bexp + 3 * 64 - topThreeWordsOfProduct(r, &w);
        }
    }
    return exp;
}

// MARK: - Arithmetic

/// multiplyFloats is Go's mpMul.
fn multiplyFloats(a: *WordArena, n: i64, x: MultiWordFloat, y: MultiWordFloat) MultiWordFloat {
    if (x.wordCount == 0 or y.wordCount == 0) {
        return ZERO_FLOAT;
    }
    const r = arenaTakeWords(a, n);
    if (n == 3 and x.wordCount <= 3 and y.wordCount <= 3) {
        var xs = [3]u64{ 0, 0, 0 };
        var ys = [3]u64{ 0, 0, 0 };
        var w: [6]u64 = undefined;
        copyWords(@as([*]u64, &xs) + idx(3 - x.wordCount), x.words, x.wordCount);
        copyWords(@as([*]u64, &ys) + idx(3 - y.wordCount), y.words, y.wordCount);
        multiplyThreeWords(&w, &xs, &ys);
        const exp = x.binaryExponent + y.binaryExponent + 64 * (x.wordCount + y.wordCount - 3);
        return .{ .words = r, .wordCount = 3, .binaryExponent = exp - topThreeWordsOfProduct(r, &w), .negative = x.negative != y.negative };
    }
    const m = arenaCurrentMark(a);
    const lw = x.wordCount + y.wordCount;
    const w = arenaTakeZeroedWords(a, lw);
    var i: usize = 0;
    while (i < idx(x.wordCount)) : (i += 1) {
        var c: u64 = 0;
        var j: usize = 0;
        while (j < idx(y.wordCount)) : (j += 1) {
            const p = ft.mul64(x.words[i], y.words[j]);
            const s1 = ft.add64(p.lo, w[i + j], 0);
            const s2 = ft.add64(s1.v, c, 0);
            w[i + j] = s2.v;
            c = p.hi +% s1.c +% s2.c;
        }
        w[i + idx(y.wordCount)] = c;
    }
    const z = normalizeIntoWords(r, n, w, lw, x.binaryExponent + y.binaryExponent, x.negative != y.negative);
    arenaReleaseToMark(a, m);
    return z;
}

/// multiplyFloatByWord is Go's mpMulWord.
fn multiplyFloatByWord(a: *WordArena, n: i64, x: MultiWordFloat, w: u64) MultiWordFloat {
    if (x.wordCount == 0 or w == 0) {
        return ZERO_FLOAT;
    }
    const r = arenaTakeWords(a, n);
    const m = arenaCurrentMark(a);
    const p = arenaTakeWords(a, x.wordCount + 1);
    var c: u64 = 0;
    var i: usize = 0;
    while (i < idx(x.wordCount)) : (i += 1) {
        const pr = ft.mul64(x.words[i], w);
        const s = ft.add64(pr.lo, c, 0);
        p[i] = s.v;
        c = pr.hi +% s.c;
    }
    p[idx(x.wordCount)] = c;
    const z = normalizeIntoWords(r, n, p, x.wordCount + 1, x.binaryExponent, x.negative);
    arenaReleaseToMark(a, m);
    return z;
}

/// divideBySmallWord (Go's divSmall) returns the quotient and remainder of hi*2^64 + lo by
/// dv, for hi < dv < 2^32.
inline fn divideBySmallWord(hi: u64, lo: u64, dv: u64, rem: *u64) u64 {
    var t = (hi << 32) | (lo >> 32);
    const qh = t / dv;
    const r = t % dv;
    t = (r << 32) | (lo & 0xffffffff);
    rem.* = t % dv;
    return (qh << 32) | (t / dv);
}

/// divideFloatByWord is Go's mpDivWord.
fn divideFloatByPowerOfTen(a: *WordArena, n: i64, x: MultiWordFloat, k: i64) MultiWordFloat {
    if (x.wordCount == 0) {
        return ZERO_FLOAT;
    }
    const r = arenaTakeWords(a, n);
    const m = arenaCurrentMark(a);
    const kw = @max(n - x.wordCount, 0) + 1;
    const lq = x.wordCount + kw;
    const q = arenaTakeWords(a, lq);
    var rem: u64 = 0;
    var i = x.wordCount - 1;
    while (i >= 0) : (i -= 1) {
        const qr = dpw.udiv128_pow10(rem, x.words[idx(i)], k);
        q[idx(i + kw)] = qr.q;
        rem = qr.r;
    }
    i = kw - 1;
    while (i >= 0) : (i -= 1) {
        const qr = dpw.udiv128_pow10(rem, 0, k);
        q[idx(i)] = qr.q;
        rem = qr.r;
    }
    const z = normalizeIntoWords(r, n, q, lq, x.binaryExponent - 64 * kw, x.negative);
    arenaReleaseToMark(a, m);
    return z;
}

fn divideFloatByWord(a: *WordArena, n: i64, x: MultiWordFloat, w: u64) MultiWordFloat {
    if (x.wordCount == 0) {
        return ZERO_FLOAT;
    }
    const r = arenaTakeWords(a, n);
    const m = arenaCurrentMark(a);
    const k = @max(n - x.wordCount, 0) + 1;
    const lq = x.wordCount + k;
    const q = arenaTakeWords(a, lq);
    var rem: u64 = 0;
    if ((w >> 32) == 0) {
        var i = x.wordCount - 1;
        while (i >= 0) : (i -= 1) {
            q[idx(i + k)] = divideBySmallWord(rem, x.words[idx(i)], w, &rem);
        }
        i = k - 1;
        while (i >= 0) : (i -= 1) {
            q[idx(i)] = divideBySmallWord(rem, 0, w, &rem);
        }
    } else {
        var i = x.wordCount - 1;
        while (i >= 0) : (i -= 1) {
            const qr = divide128By64(rem, x.words[idx(i)], w);
            q[idx(i + k)] = qr.q;
            rem = qr.r;
        }
        i = k - 1;
        while (i >= 0) : (i -= 1) {
            const qr = divide128By64(rem, 0, w);
            q[idx(i)] = qr.q;
            rem = qr.r;
        }
    }
    const z = normalizeIntoWords(r, n, q, lq, x.binaryExponent - 64 * k, x.negative);
    arenaReleaseToMark(a, m);
    return z;
}

/// shiftWordsLeft (Go's shlWords) sets r, which is zero and long enough, to w (l words) *
/// 2^s.
fn shiftWordsLeft(r: [*]u64, w: [*]const u64, l: i64, s: u64) void {
    const ws: usize = @intCast(s / 64);
    const bs: u6 = @intCast(s % 64);
    var i: usize = 0;
    while (i < idx(l)) : (i += 1) {
        r[i + ws] |= w[i] << bs;
        if (bs != 0) {
            r[i + ws + 1] = w[i] >> @intCast(64 - @as(u7, bs));
        }
    }
}

/// cmpMagnitudes is Go's mpCmpAbs.
fn cmpMagnitudes(x: MultiWordFloat, y: MultiWordFloat) i64 {
    if (x.wordCount == 0 and y.wordCount == 0) {
        return 0;
    }
    if (x.wordCount == 0) {
        return -1;
    }
    if (y.wordCount == 0) {
        return 1;
    }
    if (binaryExponentAbove(x) != binaryExponentAbove(y)) {
        return if (binaryExponentAbove(x) < binaryExponentAbove(y)) -1 else 1;
    }
    var i = x.wordCount - 1;
    var j = y.wordCount - 1;
    while (i >= 0 and j >= 0) : ({
        i -= 1;
        j -= 1;
    }) {
        if (x.words[idx(i)] != y.words[idx(j)]) {
            return if (x.words[idx(i)] < y.words[idx(j)]) -1 else 1;
        }
    }
    while (i >= 0) : (i -= 1) {
        if (x.words[idx(i)] != 0) {
            return 1;
        }
    }
    while (j >= 0) : (j -= 1) {
        if (y.words[idx(j)] != 0) {
            return -1;
        }
    }
    return 0;
}

/// addFloats is Go's mpAdd.
fn addFloats(a: *WordArena, n: i64, xIn: MultiWordFloat, yIn: MultiWordFloat) MultiWordFloat {
    var x = xIn;
    var y = yIn;
    if (x.wordCount == 0) {
        return normalizeInArena(a, n, y);
    }
    if (y.wordCount == 0) {
        return normalizeInArena(a, n, x);
    }
    if (binaryExponentAbove(x) < binaryExponentAbove(y)) {
        const t = x;
        x = y;
        y = t;
    }
    if (binaryExponentAbove(x) - binaryExponentAbove(y) > 64 * n + 64) {
        return normalizeInArena(a, n, x);
    }
    const sub = x.negative != y.negative;
    if (sub and cmpMagnitudes(x, y) < 0) {
        const t = x;
        x = y;
        y = t;
    }
    const r = arenaTakeWords(a, n);
    const m = arenaCurrentMark(a);
    const e = @min(x.binaryExponent, y.binaryExponent);
    const sx: u64 = @intCast(x.binaryExponent - e);
    const sy: u64 = @intCast(y.binaryExponent - e);
    const l = @max(x.wordCount + @as(i64, @intCast(sx / 64)), y.wordCount + @as(i64, @intCast(sy / 64))) + 2;
    const p = arenaTakeZeroedWords(a, l);
    shiftWordsLeft(p, x.words, x.wordCount, sx);
    const ws: usize = @intCast(sy / 64);
    const bs: u6 = @intCast(sy % 64);
    var c: u64 = 0;
    var low: u64 = 0;
    const t = p + ws;
    var i: usize = 0;
    while (i < idx(y.wordCount)) : (i += 1) {
        const w = y.words[i];
        const v = (w << bs) | low;
        low = 0;
        if (bs != 0) {
            low = w >> @intCast(64 - @as(u7, bs));
        }
        const s = addOrSubtract64(sub, t[i], v, c);
        t[i] = s.v;
        c = s.c;
    }
    while ((c | low) != 0) : (i += 1) {
        const s = addOrSubtract64(sub, t[i], low, c);
        t[i] = s.v;
        c = s.c;
        low = 0;
    }
    const z = normalizeIntoWords(r, n, p, l, e, x.negative);
    arenaReleaseToMark(a, m);
    return z;
}

/// addOrSubtract64 is Go's bits.Sub64 when sub, else bits.Add64.
inline fn addOrSubtract64(sub: bool, x: u64, y: u64, c: u64) struct { v: u64, c: u64 } {
    if (sub) {
        const s = ft.sub64(x, y, c);
        return .{ .v = s.v, .c = s.c };
    }
    const s = ft.add64(x, y, c);
    return .{ .v = s.v, .c = s.c };
}

/// subtractFloats is Go's mpSub.
inline fn subtractFloats(a: *WordArena, n: i64, x: MultiWordFloat, y: MultiWordFloat) MultiWordFloat {
    return addFloats(a, n, x, negateFloat(y));
}

/// wordReciprocal (Go's reciprocal) returns floor((2^128-1)/dv) - 2^64 for dv with its top
/// bit set.
inline fn wordReciprocal(dv: u64) u64 {
    // As C: without the 128/64 divide, by Moller and Granlund's table seed and Newton steps.
    return mgr.vReciprocal_64_64_mgNewton(dv);
}

/// divideByReciprocal (Go's divRecip) returns the quotient and remainder of hi*2^64 + lo
/// by dv, whose top bit is set and whose reciprocal is inv, for hi < dv.
inline fn divideByReciprocal(hi: u64, lo: u64, dv: u64, inv: u64, rem: *u64) u64 {
    const p = ft.mul64(inv, hi);
    const s0 = ft.add64(p.lo, lo, 0);
    const q0 = s0.v;
    var q = ft.add64(p.hi, hi, s0.c).v;
    q +%= 1;
    var r = lo -% (q *% dv);
    if (r > q0) {
        q -%= 1;
        r +%= dv;
    }
    if (r >= dv) {
        q +%= 1;
        r -%= dv;
    }
    rem.* = r;
    return q;
}

/// divideWords (Go's divWords) sets q (lq words) to the quotient of the integer u (lu
/// words) by v (nv words), whose top bit is set. The top word of u is zero, lq = lu - nv,
/// and u is overwritten.
fn divideWords(q: [*]u64, lq: i64, u: [*]u64, v: [*]const u64, nv: i64) void {
    const nvu = idx(nv);
    const inv = wordReciprocal(v[nvu - 1]);
    if (nv == 1) {
        var r: u64 = 0;
        var i = lq - 1;
        while (i >= 0) : (i -= 1) {
            q[idx(i)] = divideByReciprocal(r, u[idx(i)], v[0], inv, &r);
        }
        return;
    }
    const vn1 = v[nvu - 1];
    const vn2 = v[nvu - 2];
    var j = lq - 1;
    while (j >= 0) : (j -= 1) {
        const ju = idx(j);
        var qhat: u64 = ~@as(u64, 0);
        const ujn = u[ju + nvu];
        if (ujn < vn1) {
            var rhat: u64 = 0;
            qhat = divideByReciprocal(ujn, u[ju + nvu - 1], vn1, inv, &rhat);
            while (true) {
                const p = ft.mul64(qhat, vn2);
                if (p.hi < rhat or (p.hi == rhat and p.lo <= u[ju + nvu - 2])) {
                    break;
                }
                qhat -%= 1;
                rhat +%= vn1;
                if (rhat < vn1) {
                    break;
                }
            }
        }
        var borrow: u64 = 0;
        var carry: u64 = 0;
        var i: usize = 0;
        while (i < nvu) : (i += 1) {
            const p = ft.mul64(qhat, v[i]);
            const s = ft.add64(p.lo, carry, 0);
            carry = p.hi +% s.c;
            const t = ft.sub64(u[ju + i], s.v, borrow);
            u[ju + i] = t.v;
            borrow = t.c;
        }
        const t = ft.sub64(u[ju + nvu], carry, borrow);
        u[ju + nvu] = t.v;
        borrow = t.c;
        if (borrow != 0) {
            qhat -%= 1;
            var c: u64 = 0;
            i = 0;
            while (i < nvu) : (i += 1) {
                const s = ft.add64(u[ju + i], v[i], c);
                u[ju + i] = s.v;
                c = s.c;
            }
            u[ju + nvu] +%= c;
        }
        q[ju] = qhat;
    }
}

/// divideFloats is Go's mpDiv.
fn divideFloats(a: *WordArena, n: i64, x: MultiWordFloat, y: MultiWordFloat) MultiWordFloat {
    if (x.wordCount == 0) {
        return ZERO_FLOAT;
    }
    const r = arenaTakeWords(a, n);
    const m = arenaCurrentMark(a);
    const k = @max(n + 1 + y.wordCount - x.wordCount, 0);
    const lu = k + x.wordCount + 1;
    const u = arenaTakeZeroedWords(a, lu);
    copyWords(u + idx(k), x.words, x.wordCount);
    const lq = lu - y.wordCount;
    const q = arenaTakeWords(a, lq);
    divideWords(q, lq, u, y.words, y.wordCount);
    const z = normalizeIntoWords(r, n, q, lq, x.binaryExponent - 64 * k - y.binaryExponent, x.negative != y.negative);
    arenaReleaseToMark(a, m);
    return z;
}

/// The most words divideWordStrings takes in its dividend or its divisor.
pub const WORD_STRING_MAX_WORDS: usize = 24;

/// divideWordStrings sets quotient to floor(dividend / divisor), where both are unsigned
/// integers stored as words, least significant first, and returns whether the remainder is
/// nonzero. divisor's top word is not zero, divisorCount <= dividendCount <=
/// WORD_STRING_MAX_WORDS, and quotient has room for dividendCount - divisorCount + 2 words,
/// the top ones zero.
pub fn divideWordStrings(quotient: [*]u64, dividend: [*]const u64, dividendCount: usize, divisor: [*]const u64, divisorCount: usize) bool {
    if (divisorCount == 1) {
        // One word: the reciprocal division (divideByReciprocal) on the divisor shifted up
        // to set its top bit, and the dividend shifted with it.
        const shift: u6 = @intCast(@clz(divisor[0]));
        const back: u6 = @truncate(64 - @as(u7, shift)); // used only when shift != 0
        const normalized = divisor[0] << shift;
        const inverse = wordReciprocal(normalized);
        var remainder: u64 = if (shift == 0) 0 else (dividend[dividendCount - 1] >> back);
        var i: usize = dividendCount;
        while (i > 0) {
            i -= 1;
            const below: u64 = if (i > 0) dividend[i - 1] else 0;
            const word = if (shift == 0) dividend[i] else ((dividend[i] << shift) | (below >> back));
            quotient[i] = divideByReciprocal(remainder, word, normalized, inverse, &remainder);
        }
        quotient[dividendCount] = 0;
        return remainder != 0;
    }
    // Knuth's algorithm D (divideWords) on the operands shifted so that the divisor's top
    // bit is set, with a zero word on top of the dividend.
    var shiftedDivisor: [WORD_STRING_MAX_WORDS]u64 = undefined;
    var shiftedDividend: [WORD_STRING_MAX_WORDS + 2]u64 = undefined;
    const shift: u6 = @intCast(@clz(divisor[divisorCount - 1]));
    const back: u6 = @truncate(64 - @as(u7, shift)); // used only when shift != 0
    var i: usize = divisorCount;
    while (i > 0) {
        i -= 1;
        const below: u64 = if (i > 0) divisor[i - 1] else 0;
        shiftedDivisor[i] = if (shift == 0) divisor[i] else ((divisor[i] << shift) | (below >> back));
    }
    i = dividendCount + 1;
    while (i > 0) {
        i -= 1;
        const word: u64 = if (i < dividendCount) dividend[i] else 0;
        const below: u64 = if (i > 0) dividend[i - 1] else 0;
        shiftedDividend[i] = if (shift == 0) word else ((word << shift) | (below >> back));
    }
    shiftedDividend[dividendCount + 1] = 0;
    const dividendWords = dividendCount + 2;
    divideWords(quotient, @intCast(dividendWords - divisorCount), &shiftedDividend, &shiftedDivisor, @intCast(divisorCount));
    for (0..divisorCount) |k| {
        if (shiftedDividend[k] != 0) {
            return true;
        }
    }
    return false;
}

// MARK: - 128-bit integers

/// powerOfTen128 (Go's pow10U) returns 10^k, for k in [0, 38].
pub inline fn powerOfTen128(k: i64) u128 {
    return (@as(u128, ft.p10hi(k)) << 64) | ft.p10lo(k);
}

inline fn lowWord(a: u128) u64 {
    return @truncate(a);
}
inline fn highWord(a: u128) u64 {
    return @truncate(a >> 64);
}

/// isOneUnsigned128 is Go's isOneU.
inline fn isOneUnsigned128(a: u128) bool {
    return a == 1;
}

/// multiplyUnsigned128 (Go's mulU) returns a * b and whether it fits in 128 bits (the
/// product is 0 when both have a high word).
fn multiplyUnsigned128(a: u128, b: u128) struct { v: u128, fits: bool } {
    if (highWord(a) != 0 and highWord(b) != 0) {
        return .{ .v = 0, .fits = false };
    }
    const p = ft.mul64(lowWord(a), lowWord(b));
    const p1 = ft.mul64(highWord(a), lowWord(b));
    const p2 = ft.mul64(lowWord(a), highWord(b));
    const s1 = ft.add64(p.hi, p1.lo, 0);
    const s2 = ft.add64(s1.v, p2.lo, 0);
    return .{ .v = (@as(u128, s2.v) << 64) | p.lo, .fits = (p1.hi | p2.hi | s1.c | s2.c) == 0 };
}

/// divideUnsigned128ByWord (Go's divWordU) returns the quotient and remainder of a by dv.
inline fn divideUnsigned128ByWord(a: u128, dv: u64) struct { q: u128, r: u64 } {
    const hi = highWord(a);
    const qh = hi / dv;
    const lo = divide128By64(hi % dv, lowWord(a), dv);
    return .{ .q = (@as(u128, qh) << 64) | lo.q, .r = lo.r };
}

/// bitLengthUnsigned128 is Go's lenU.
inline fn bitLengthUnsigned128(a: u128) i64 {
    return 128 - @as(i64, @clz(a));
}

/// decimalDigitCount128 (Go's digitsU) returns the number of decimal digits of a, and 0
/// for zero.
fn decimalDigitCount128(a: u128) i64 {
    var dg = (bitLengthUnsigned128(a) * 1233) >> 12;
    if (dg < 39 and a >= powerOfTen128(dg)) {
        dg += 1;
    }
    return dg;
}

const Stripped128 = struct { c: u128, n: i64 };

/// stripTrailingZeros128 (Go's stripU) returns a nonzero a without its trailing decimal
/// zeros, and how many there were.
fn stripTrailingZeros128(aIn: u128) Stripped128 {
    var a = aIn;
    var n: i64 = 0;
    while ((a & 1) == 0) {
        const qr = divideUnsigned128ByWord(a, 10);
        if (qr.r != 0) {
            break;
        }
        a = qr.q;
        n += 1;
    }
    return .{ .c = a, .n = n };
}

/// powerUnsigned128 (Go's powU) returns a^n and whether it fits in 128 bits.
fn powerUnsigned128(a: u128, n: u64) struct { v: u128, ok: bool } {
    const l: u64 = @intCast(bitLengthUnsigned128(a));
    if (l > 1 and (n >= 128 or (l - 1) * n >= 128)) {
        return .{ .v = 0, .ok = false };
    }
    var r: u128 = 1;
    var i = bitLength64(n) - 1;
    while (i >= 0) : (i -= 1) {
        var m = multiplyUnsigned128(r, r);
        r = m.v;
        if (!m.fits) {
            return .{ .v = r, .ok = false };
        }
        if (((n >> @intCast(i)) & 1) != 0) {
            m = multiplyUnsigned128(r, a);
            r = m.v;
            if (!m.fits) {
                return .{ .v = r, .ok = false };
            }
        }
    }
    return .{ .v = r, .ok = true };
}

// MARK: - Decimals

/// FAR_EXPONENT is an exponent beyond every format's range in either direction (Go's
/// farExp).
const FAR_EXPONENT: i64 = 1 << 24;

/// clampExponent is Go's clampExp.
inline fn clampExponent(e: i64) i64 {
    return @min(@max(e, -FAR_EXPONENT), FAR_EXPONENT);
}

/// multiplyExponent (Go's mulExp) returns e * n, limited to +-2*farExp.
fn multiplyExponent(e: i64, n: i64) i64 {
    if (e == 0 or n == 0) {
        return 0;
    }
    if (n > FAR_EXPONENT or n < -FAR_EXPONENT) {
        if ((e < 0) != (n < 0)) {
            return -2 * FAR_EXPONENT;
        }
        return 2 * FAR_EXPONENT;
    }
    return e * n;
}

const DECIMAL128_DIGITS: i64 = 34; // decimal128's digits

/// nanResult is Go's resNaN.
inline fn nanResult() UnroundedResult {
    return .{ .value = .{ .kind = .nan }, .sticky = false };
}
/// infinityResult is Go's resInf.
inline fn infinityResult(neg: bool) UnroundedResult {
    return .{ .value = .{ .kind = .infinity, .negative = neg }, .sticky = false };
}
/// zeroResult is Go's resZero.
inline fn zeroResult(neg: bool, e: i64) UnroundedResult {
    return .{ .value = .{ .negative = neg, .exponent = clampExponent(e) }, .sticky = false };
}
/// oneResult is Go's resOne.
inline fn oneResult() UnroundedResult {
    return .{ .value = .{ .coefficient = 1 }, .sticky = false };
}

/// exactResult (Go's exact) returns the result for the exact value (-1)^neg * c * 10^e,
/// written with the exponent nearest to pref that the precision allows.
fn exactResult(neg: bool, cIn: u128, eIn: i64, pref: i64) UnroundedResult {
    if (cIn == 0) {
        return zeroResult(neg, pref);
    }
    var c = cIn;
    var e = eIn;
    const k = @min(e - pref, DECIMAL128_DIGITS - decimalDigitCount128(c));
    if (k > 0) {
        c = multiplyUnsigned128(c, powerOfTen128(k)).v;
        e -= k;
    }
    return .{ .value = .{ .negative = neg, .coefficient = c, .exponent = clampExponent(e) }, .sticky = false };
}

const StrippedOperand = struct { c: u128, e: i64 };

/// stripOperandTrailingZeros (Go's strip) returns x, finite and not zero, with no trailing
/// zeros.
inline fn stripOperandTrailingZeros(x: UnpackedDecimal) StrippedOperand {
    const s = stripTrailingZeros128(x.coefficient);
    return .{ .c = s.c, .e = x.exponent + s.n };
}

/// isExactlyOne is Go's isOne.
inline fn isExactlyOne(c: u128, e: i64) bool {
    return isOneUnsigned128(c) and e == 0;
}
/// isBelowOne is Go's belowOne.
inline fn isBelowOne(c: u128, e: i64) bool {
    return decimalDigitCount128(c) + e <= 0;
}
/// isZeroOperand is Go's decIsZero.
inline fn isZeroOperand(x: UnpackedDecimal) bool {
    return x.kind == .finite and x.coefficient == 0;
}

const ExactPowerResult = struct { N: u128, exp: i64 };

/// exactPower (Go's powExact) returns (c * 10^e)^n as N * 10^exp when that is a decimal of
/// at most 38 digits; c has no trailing zeros and n is not 0.
fn exactPower(cIn: u128, e: i64, n: i64) ?ExactPowerResult {
    var c = cIn;
    var exp = multiplyExponent(e, n);
    if (isOneUnsigned128(c)) {
        return .{ .N = c, .exp = exp };
    }
    if (n > 127 or n < -127) {
        return null;
    }
    if (n > 0) {
        const p = powerUnsigned128(c, @intCast(n));
        return if (p.ok) .{ .N = p.v, .exp = exp } else null;
    }
    const m = -n;
    if ((c & (c -% 1)) == 0) {
        // 1/2^a = 5^a / 10^a
        const aa = (bitLengthUnsigned128(c) - 1) * m;
        if (aa > 55) {
            return null;
        }
        const p = powerUnsigned128(5, @intCast(aa));
        exp -= aa;
        return if (p.ok) .{ .N = p.v, .exp = exp } else null;
    }
    // 1/5^b = 2^b / 10^b
    var b: i64 = 0;
    while (true) {
        const qr = divideUnsigned128ByWord(c, 5);
        if (qr.r != 0) {
            break;
        }
        c = qr.q;
        b += 1;
    }
    if (!isOneUnsigned128(c) or b * m > 127) {
        return null;
    }
    b *= m;
    exp -= b;
    return .{ .N = @as(u128, 1) << @intCast(b), .exp = exp };
}

const OnePlus = struct { c: u128, e: i64, ok: bool };

/// onePlusOperand (Go's onePlus) returns 1 + x as c * 10^e with c below 10^38 and no
/// trailing zeros, if it can be written so. x is finite, not zero and above -1. When it
/// cannot, c and e are x without its trailing zeros.
fn onePlusOperand(x: UnpackedDecimal) OnePlus {
    const s = stripOperandTrailingZeros(x);
    const c = s.c;
    const e = s.e;
    if (e >= 0) {
        if (x.negative or e > 37) {
            return .{ .c = c, .e = e, .ok = false };
        }
        const m = multiplyUnsigned128(c, powerOfTen128(e));
        if (!m.fits or m.v >= powerOfTen128(38)) {
            return .{ .c = c, .e = e, .ok = false };
        }
        const t = stripTrailingZeros128(m.v + 1);
        return .{ .c = t.c, .e = t.n, .ok = t.c < powerOfTen128(38) };
    }
    if (-e > 37) {
        return .{ .c = c, .e = e, .ok = false };
    }
    const one = powerOfTen128(-e);
    const t = stripTrailingZeros128(if (x.negative) one -% c else one +% c);
    return .{ .c = t.c, .e = e + t.n, .ok = true };
}

// MARK: - Constants

const LOG_CONSTANT_WORDS: i64 = 9;
const MAX_POWER_OF_TEN_RECIPROCAL: i64 = 38;

/// powerOfTenReciprocal returns the first 192 bits of 10^-k (k in [1, 38]) from the table.
inline fn powerOfTenReciprocal(k: i64) MultiWordFloat {
    return .{ .words = &tables.MP_POWER_OF_TEN_RECIPROCALS[idx(k - 1)], .wordCount = 3, .binaryExponent = -(bitLengthUnsigned128(powerOfTen128(k)) + 191), .negative = false };
}

// MARK: - Powers of ten

/// powerOfTenFloat is Go's mpPow10.
fn powerOfTenFloat(a: *WordArena, n: i64, e: i64) MultiWordFloat {
    const u: u64 = @abs(e);
    const m0 = arenaCurrentMark(a);
    if (u < 20) {
        if (e < 0) {
            return arenaReleaseKeeping(a, m0, divideFloatByPowerOfTen(a, n, floatFromWord(a, n, 1), @intCast(u)));
        }
        return floatFromWord(a, n, pow10_64(@intCast(u)));
    }
    const slot = arenaTakeWords(a, n + 1);
    var r = oneIntoWords(slot, n + 1);
    const p = floatFromWord(a, n + 1, 10);
    var i = bitLength64(u) - 1;
    while (i >= 0) : (i -= 1) {
        const m = arenaCurrentMark(a);
        var t = multiplyFloats(a, n + 1, r, r);
        if (((u >> @intCast(i)) & 1) != 0) {
            t = multiplyFloats(a, n + 1, t, p);
        }
        r = copyIntoSlot(slot, t);
        arenaReleaseToMark(a, m);
    }
    if (e < 0) {
        return arenaReleaseKeeping(a, m0, divideFloats(a, n, floatFromWord(a, n + 1, 1), r));
    }
    return arenaReleaseKeeping(a, m0, normalizeInArena(a, n, .{ .words = r.words, .wordCount = r.wordCount, .binaryExponent = r.binaryExponent, .negative = false }));
}

const MAX_EXACT_POWER_OF_TEN: i64 = 76;

/// exactPowerOfTenFloat is Go's mpPow10Exact.
fn exactPowerOfTenFloat(a: *WordArena, k: i64) MultiWordFloat {
    if (k <= 38) {
        const p = powerOfTen128(k);
        if (highWord(p) == 0) {
            return floatFromWord(a, 1, lowWord(p));
        }
        return floatFromUnsigned128(a, 2, p);
    }
    const x = powerOfTen128(38);
    const y = powerOfTen128(k - 38);
    var w: [4]u64 = undefined;
    var p = ft.mul64(lowWord(x), lowWord(y));
    w[0] = p.lo;
    w[1] = p.hi;
    p = ft.mul64(highWord(x), lowWord(y));
    var s = ft.add64(w[1], p.lo, 0);
    w[1] = s.v;
    w[2] = p.hi +% s.c;
    p = ft.mul64(lowWord(x), highWord(y));
    s = ft.add64(w[1], p.lo, 0);
    w[1] = s.v;
    s = ft.add64(w[2], p.hi, s.c);
    w[2] = s.v;
    w[3] = s.c;
    p = ft.mul64(highWord(x), highWord(y));
    s = ft.add64(w[2], p.lo, 0);
    w[2] = s.v;
    w[3] +%= p.hi +% s.c;
    var l: i64 = 4;
    while (w[idx(l - 1)] == 0) {
        l -= 1;
    }
    return normalizeIntoWords(arenaTakeWords(a, l), l, &w, l, 0, false);
}

/// floatFromDecimal (Go's mpDec) returns (-1)^neg * c * 10^e to within four units in the
/// last of n words.
fn floatFromDecimal(a: *WordArena, n: i64, neg: bool, c: u128, e: i64) MultiWordFloat {
    if (e < 0 and -e <= MAX_POWER_OF_TEN_RECIPROCAL and n == 3) {
        var store: [3]u64 = undefined;
        var t = WordArena{ .words = &store, .used = 0, .capacity = 3 };
        var v = multiplyFloats(a, n, floatFromUnsigned128(&t, n, c), powerOfTenReciprocal(-e));
        v.negative = neg;
        return v;
    }
    const m = arenaCurrentMark(a);
    var v = floatFromUnsigned128(a, n, c);
    if (e > 0 and e < 20) {
        v = multiplyFloatByWord(a, n, v, pow10_64(e));
    } else if (e < 0 and -e < 20) {
        v = divideFloatByPowerOfTen(a, n, v, -e);
    } else if (e > 0 and e <= MAX_EXACT_POWER_OF_TEN) {
        v = multiplyFloats(a, n, v, exactPowerOfTenFloat(a, e));
    } else if (e < 0 and -e <= MAX_EXACT_POWER_OF_TEN) {
        v = divideFloats(a, n, v, exactPowerOfTenFloat(a, -e));
    } else if (e != 0) {
        v = multiplyFloats(a, n, v, powerOfTenFloat(a, n, e));
    }
    v.negative = neg;
    return arenaReleaseKeeping(a, m, v);
}

/// scaleByPowerOfTen (Go's mpScale10) returns v * 10^-q to within four units in the last
/// of n words.
fn scaleByPowerOfTen(a: *WordArena, n: i64, v: MultiWordFloat, q: i64) MultiWordFloat {
    var store: [4]u64 = undefined;
    var t = WordArena{ .words = &store, .used = 0, .capacity = 4 };
    if (q == 0) {
        return normalizeInArena(a, n, v);
    }
    if (q > 0 and q <= MAX_POWER_OF_TEN_RECIPROCAL and n == 3) {
        return multiplyFloats(a, n, v, powerOfTenReciprocal(q));
    }
    if (q < 0 and q >= -MAX_EXACT_POWER_OF_TEN) {
        return multiplyFloats(a, n, v, exactPowerOfTenFloat(&t, -q));
    }
    if (q > 0 and q <= MAX_EXACT_POWER_OF_TEN) {
        return divideFloats(a, n, v, exactPowerOfTenFloat(&t, q));
    }
    const m = arenaCurrentMark(a);
    return arenaReleaseKeeping(a, m, multiplyFloats(a, n, v, powerOfTenFloat(a, n, -q)));
}

// MARK: - Powers, logarithms, the exponential

/// The outcomes of an evaluation other than a value (Go's ev* constants).
const EvaluationOutcome = enum { value, justAbove, justBelow, overflow, underflow };

const MAX_POWER_BY_SQUARING: i64 = 1 << 20;

/// integerPower (Go's mpPowInt) returns b^k for a positive b and |k| <= 2^20, by repeated
/// squaring.
fn integerPower(a: *WordArena, n: i64, b: MultiWordFloat, k: i64, ev: *EvaluationOutcome) MultiWordFloat {
    const u: u64 = @abs(k);
    var huge = false;
    var tiny = false;
    const t = binaryExponentAbove(b);
    if (t > 1) {
        huge = u * @as(u64, @intCast(t - 1)) > (@as(u64, 1) << 24);
    } else if (t < 0) {
        tiny = u * @as(u64, @intCast(-t)) > (@as(u64, 1) << 24);
    }
    if ((huge and k > 0) or (tiny and k < 0)) {
        ev.* = .overflow;
        return ZERO_FLOAT;
    }
    if (huge or tiny) {
        ev.* = .underflow;
        return ZERO_FLOAT;
    }
    ev.* = .value;
    const m0 = arenaCurrentMark(a);
    const slot = arenaTakeWords(a, n);
    if (u == 0) {
        return oneIntoWords(slot, n);
    }
    var r: MultiWordFloat = undefined;
    if (n == 3 and b.wordCount == 3) {
        var w: [3]u64 = undefined;
        const exp = powerOfThreeWords(&w, b.words, b.binaryExponent, u);
        slot[0] = w[0];
        slot[1] = w[1];
        slot[2] = w[2];
        r = .{ .words = slot, .wordCount = 3, .binaryExponent = exp, .negative = false };
    } else {
        r = normalizeIntoWords(slot, n, b.words, b.wordCount, b.binaryExponent, b.negative);
        var i = bitLength64(u) - 2;
        while (i >= 0 and !a.overflowed) : (i -= 1) {
            const m = arenaCurrentMark(a);
            var tt = multiplyFloats(a, n, r, r);
            if (((u >> @intCast(i)) & 1) != 0) {
                tt = multiplyFloats(a, n, tt, b);
            }
            r = copyIntoSlot(slot, tt);
            arenaReleaseToMark(a, m);
        }
    }
    if (k < 0) {
        r = divideFloats(a, n, floatFromWord(a, n, 1), r);
    }
    return arenaReleaseKeeping(a, m0, r);
}

/// seriesTermWords is Go's termWords.
inline fn seriesTermWords(n: i64, top: i64) i64 {
    return @min(@max(@divTrunc(64 * n + top + 8 + bitLength64(@intCast(n)) + 63, 64), 1), n);
}

/// truncateToTopWords (Go's mpTop) returns x truncated to its first k words, if it has
/// more.
inline fn truncateToTopWords(x: MultiWordFloat, k: i64) MultiWordFloat {
    var r = x;
    const dd = x.wordCount - k;
    if (dd > 0) {
        r.words = x.words + idx(dd);
        r.wordCount = k;
        r.binaryExponent += 64 * dd;
    }
    return r;
}

/// multiplyFloatByInteger is Go's mpMulInt.
inline fn multiplyFloatByInteger(a: *WordArena, n: i64, x: MultiWordFloat, k: i64) MultiWordFloat {
    if (k < 0) {
        return negateFloat(multiplyFloatByWord(a, n, x, @abs(k)));
    }
    return multiplyFloatByWord(a, n, x, @intCast(k));
}

/// twiceAtanh (Go's mpAtanh2) returns 2 atanh(z) = ln((1+z)/(1-z)), for |z| <= 1/2.
fn twiceAtanh(a: *WordArena, n: i64, z: MultiWordFloat) MultiWordFloat {
    if (z.wordCount == 0) {
        return ZERO_FLOAT;
    }
    const m0 = arenaCurrentMark(a);
    const w = multiplyFloats(a, n, z, z);
    const sumSlot = arenaTakeWords(a, n);
    const pSlot = arenaTakeWords(a, n);
    var sum = oneIntoWords(sumSlot, n);
    var p = copyIntoSlot(pSlot, sum);
    var k: u64 = 3;
    while (!a.overflowed) : (k += 2) {
        const m = arenaCurrentMark(a);
        const nk = seriesTermWords(n, binaryExponentAbove(p) + binaryExponentAbove(w));
        p = copyIntoSlot(pSlot, multiplyFloats(a, nk, truncateToTopWords(p, nk), truncateToTopWords(w, nk)));
        if (p.wordCount == 0 or binaryExponentAbove(p) < -(64 * n + 2)) {
            break;
        }
        sum = copyIntoSlot(sumSlot, addFloats(a, n, sum, divideFloatByWord(a, nk, p, k)));
        arenaReleaseToMark(a, m);
    }
    return arenaReleaseKeeping(a, m0, scaleByPowerOfTwo(multiplyFloats(a, n, z, sum), 1));
}

/// ln2BySeries is Go's mpLn2Series.
fn ln2BySeries(a: *WordArena, n: i64) MultiWordFloat {
    const m = arenaCurrentMark(a);
    return arenaReleaseKeeping(a, m, twiceAtanh(a, n, divideFloatByWord(a, n, floatFromWord(a, n, 1), 3)));
}

/// ln2Float is Go's mpLn2.
fn ln2Float(a: *WordArena, n: i64) MultiWordFloat {
    if (n <= LOG_CONSTANT_WORDS) {
        return .{ .words = @as([*]const u64, &tables.MP_LN2_WORDS) + idx(LOG_CONSTANT_WORDS - n), .wordCount = n, .binaryExponent = tables.MP_LN2_BINARY_EXPONENT + 64 * (LOG_CONSTANT_WORDS - n), .negative = false };
    }
    return ln2BySeries(a, n);
}

/// ln10Float is Go's mpLn10.
fn ln10Float(a: *WordArena, n: i64) MultiWordFloat {
    if (n <= LOG_CONSTANT_WORDS) {
        return .{ .words = @as([*]const u64, &tables.MP_LN10_WORDS) + idx(LOG_CONSTANT_WORDS - n), .wordCount = n, .binaryExponent = tables.MP_LN10_BINARY_EXPONENT + 64 * (LOG_CONSTANT_WORDS - n), .negative = false };
    }
    const m = arenaCurrentMark(a);
    return arenaReleaseKeeping(a, m, addFloats(a, n, multiplyFloatByWord(a, n, ln2BySeries(a, n), 3), twiceAtanh(a, n, divideFloatByWord(a, n, floatFromWord(a, n, 1), 9))));
}

/// multiplyWordsTo128 is Go's mulWordU.
inline fn multiplyWordsTo128(x: u64, y: u64) u128 {
    return @as(u128, x) * @as(u128, y);
}

/// naturalLog (Go's mpLn) returns ln(c * 10^e), for 0 < c < 10^38. The value must not be
/// 1.
fn naturalLog(a: *WordArena, n: i64, c: u128, e: i64) MultiWordFloat {
    var dg = decimalDigitCount128(c) - 1;
    var p = powerOfTen128(dg);
    if (c >= p +% (p +% p)) {
        dg += 1;
    }
    p = powerOfTen128(dg);
    var b = bitLengthUnsigned128(c) - bitLengthUnsigned128(p);
    const m0 = arenaCurrentMark(a);
    const tc = floatFromUnsigned128(a, 1, c).words[0];
    const tp = floatFromUnsigned128(a, 1, p).words[0];
    if (multiplyWordsTo128(tc, 70) >= multiplyWordsTo128(tp, 99)) {
        b += 1;
    } else if (multiplyWordsTo128(tc, 99) < multiplyWordsTo128(tp, 70)) {
        b -= 1;
    }
    var num = floatFromUnsigned128(a, n, c);
    var den = floatFromUnsigned128(a, n, p);
    if (b < 0) {
        num = scaleByPowerOfTwo(num, -b);
    } else {
        den = scaleByPowerOfTwo(den, b);
    }
    const z = divideFloats(a, n, subtractFloats(a, n, num, den), addFloats(a, n, num, den));
    var v = twiceAtanh(a, n, z);
    if (b != 0) {
        v = addFloats(a, n, v, multiplyFloatByInteger(a, n, ln2Float(a, n), b));
    }
    if (e + dg != 0) {
        v = addFloats(a, n, v, multiplyFloatByInteger(a, n, ln10Float(a, n), e + dg));
    }
    return arenaReleaseKeeping(a, m0, v);
}

/// naturalLogOnePlus (Go's mpLn1p) returns ln(1+x) for a finite x above -1 and not zero.
fn naturalLogOnePlus(a: *WordArena, n: i64, x: UnpackedDecimal) MultiWordFloat {
    const b = onePlusOperand(x);
    if (b.ok) {
        return naturalLog(a, n, b.c, b.e);
    }
    const m = arenaCurrentMark(a);
    const s = stripOperandTrailingZeros(x);
    const xf = floatFromDecimal(a, n, x.negative, s.c, s.e);
    const two = floatFromWord(a, n, 2);
    if (s.e < 0) {
        return arenaReleaseKeeping(a, m, twiceAtanh(a, n, divideFloats(a, n, xf, addFloats(a, n, two, xf))));
    }
    const inv = divideFloats(a, n, floatFromWord(a, n, 1), xf);
    return arenaReleaseKeeping(a, m, addFloats(a, n, naturalLog(a, n, s.c, s.e), twiceAtanh(a, n, divideFloats(a, n, inv, addFloats(a, n, two, inv)))));
}

/// wordAtBit returns the 64 bits of x's words from bit p up.
fn wordAtBit(x: MultiWordFloat, p: i64) u64 {
    const i = p >> 6;
    const s: u6 = @intCast(p & 63);
    var w: u64 = 0;
    if (i < x.wordCount) {
        w = x.words[idx(i)] >> s;
    }
    if (s != 0 and i + 1 < x.wordCount) {
        w |= x.words[idx(i + 1)] << @intCast(64 - @as(u7, s));
    }
    return w;
}

const IntegerPart = struct { hi: u64, lo: u64, near: bool, fits: bool };

/// integerPartAndNearness (Go's mpFloor) returns the integer part of |x| as a 128-bit
/// integer; near reports that the fraction is within 2^guard units of x's last bit of 0 or
/// of 1. fits is false if the integer part does not fit or x has too few fraction bits.
fn integerPartAndNearness(x: MultiWordFloat, guard: i64) IntegerPart {
    const fracBits = -x.binaryExponent;
    if (x.wordCount == 0 or fracBits < guard + 2 or binaryExponentAbove(x) > 128) {
        return .{ .hi = 0, .lo = 0, .near = false, .fits = false };
    }
    var zeros = true;
    var ones = true;
    var p = guard;
    while (p < fracBits) : (p += 64) {
        var w = wordAtBit(x, p);
        const k = fracBits - p;
        if (k < 64) {
            const k6: u6 = @intCast(k);
            w |= ~@as(u64, 0) << k6;
            if (w != ~@as(u64, 0)) {
                ones = false;
            }
            w &= ~(~@as(u64, 0) << k6);
            if (w != 0) {
                zeros = false;
            }
            break;
        }
        if (w != 0) {
            zeros = false;
        }
        if (w != ~@as(u64, 0)) {
            ones = false;
        }
    }
    return .{ .hi = wordAtBit(x, fracBits + 64), .lo = wordAtBit(x, fracBits), .near = zeros or ones, .fits = true };
}

/// exponentialOfSmall is Go's mpExpSmall.
fn exponentialOfSmall(a: *WordArena, n: i64, rIn: MultiWordFloat) MultiWordFloat {
    const j = 12;
    const m0 = arenaCurrentMark(a);
    const sumSlot = arenaTakeWords(a, n);
    const termSlot = arenaTakeWords(a, n);
    var sum = oneIntoWords(sumSlot, n);
    if (rIn.wordCount != 0) {
        const r = scaleByPowerOfTwo(rIn, -j);
        var m = arenaCurrentMark(a);
        sum = copyIntoSlot(sumSlot, addFloats(a, n, sum, r));
        arenaReleaseToMark(a, m);
        var term = r;
        var i: u64 = 2;
        while (!a.overflowed) : (i += 1) {
            m = arenaCurrentMark(a);
            const ni = seriesTermWords(n, binaryExponentAbove(term) + binaryExponentAbove(r));
            term = copyIntoSlot(termSlot, divideFloatByWord(a, ni, multiplyFloats(a, ni, truncateToTopWords(term, ni), truncateToTopWords(r, ni)), i));
            if (term.wordCount == 0 or binaryExponentAbove(term) < -(64 * n + 2)) {
                break;
            }
            sum = copyIntoSlot(sumSlot, addFloats(a, n, sum, term));
            arenaReleaseToMark(a, m);
        }
    }
    var i: i64 = 0;
    while (i < j) : (i += 1) {
        const m = arenaCurrentMark(a);
        sum = copyIntoSlot(sumSlot, multiplyFloats(a, n, sum, sum));
        arenaReleaseToMark(a, m);
    }
    return arenaReleaseKeeping(a, m0, sum);
}

/// exponential (Go's mpExp) returns e^t, t not zero.
fn exponential(a: *WordArena, n: i64, t: MultiWordFloat, ev: *EvaluationOutcome) MultiWordFloat {
    ev.* = .value;
    if (binaryExponentAbove(t) > 15) {
        ev.* = if (t.negative) .underflow else .overflow;
        return ZERO_FLOAT;
    }
    if (binaryExponentAbove(t) < -(64 * n - 50)) {
        ev.* = if (t.negative) .justBelow else .justAbove;
        return ZERO_FLOAT;
    }
    if (binaryExponentAbove(t) < -1) {
        return exponentialOfSmall(a, n, t);
    }
    const m = arenaCurrentMark(a);
    const ln2 = ln2Float(a, n + 1);
    const halfWord = [1]u64{@as(u64, 1) << 63};
    const half = MultiWordFloat{ .words = &halfWord, .wordCount = 1, .binaryExponent = -64, .negative = t.negative };
    const ip = integerPartAndNearness(addFloats(a, 2, divideFloats(a, 2, t, ln2), half), 0);
    var k: i64 = @bitCast(ip.lo);
    if (t.negative) {
        k = -%k;
    }
    const r = subtractFloats(a, n + 1, t, multiplyFloatByInteger(a, n + 1, ln2, k));
    return arenaReleaseKeeping(a, m, scaleByPowerOfTwo(exponentialOfSmall(a, n, normalizeInArena(a, n, r)), k));
}

// MARK: - The digits

const GUARD_BITS: i64 = 44;
const LOG10_TWO: i64 = 330985980541; // log10(2) * 2^40, truncated

const LeadingDigits = struct { c: u128, q: i64, ok: bool };

/// leadingDecimalDigits (Go's mpDigits) returns the first k digits of v, which is
/// positive: c with 10^(k-1) <= c < 10^k and c <= v/10^q < c+1. ok is false if an error of
/// up to 2^GUARD_BITS units in the last place of v could change c.
fn leadingDecimalDigits(a: *WordArena, n: i64, v: MultiWordFloat, k: i64) LeadingDigits {
    var q = (((binaryExponentAbove(v) - 1) * LOG10_TWO) >> 40) - (k - 1);
    var c: u128 = 0;
    var qOut: i64 = q;
    var attempt: i64 = 0;
    while (attempt < 4) : (attempt += 1) {
        const m = arenaCurrentMark(a);
        const ip = integerPartAndNearness(scaleByPowerOfTen(a, n, v, q), GUARD_BITS);
        arenaReleaseToMark(a, m);
        c = (@as(u128, ip.hi) << 64) | ip.lo;
        qOut = q;
        if (!ip.fits or c >= powerOfTen128(k)) {
            q += 1;
        } else if (c < powerOfTen128(k - 1)) {
            q -= 1;
        } else {
            return .{ .c = c, .q = qOut, .ok = !ip.near };
        }
    }
    return .{ .c = c, .q = q, .ok = false };
}

// MARK: - Evaluation

const EvaluationKind = enum {
    powerBySquaring,
    compoundOfHuge,
    powerByLog,
    compoundByLog,
    exp, // Go's evalExp: e^(+-c * 10^e)
    log, // Go's evalLog: |ln(c * 10^e)|
    log10, // Go's evalLog10: |log10(c * 10^e)|
    rootn, // Go's evalRootn: the nth root of c * 10^e
    pow, // Go's evalPow: (c * 10^e)^(+-c2 * 10^e2)
    exp10, // not in Go: 10^(+-c * 10^e), as e^(x ln 10)
    logOnePlus, // not in Go: |ln(1 + x)|, |log2(1 + x)| or |log10(1 + x)|
    expMinusOne, // not in Go: |e^x - 1|, |2^x - 1| or |10^x - 1|
    exp2, // Go's evalExp with base 2: 2^(+-c * 10^e), as e^(x ln 2)
    log2, // Go's evalLog2: |log2(c * 10^e)|
};

/// A value for evaluateWithRisingPrecision to compute (Go's eval).
const Evaluation = struct {
    kind: EvaluationKind,
    /// the base of a power, the operand of exp, log or rootn: baseCoefficient *
    /// 10^baseExponent, without trailing zeros
    baseCoefficient: u128 = 0,
    baseExponent: i64 = 0,
    power: i64 = 0, // the count of a power or a root
    compoundOperand: UnpackedDecimal = .{}, // the operand of a compound or of ln(1 + x)
    farBit: i64 = 0, // compoundOfHuge (Go's evalCompoundFar): 2|n|/x is below 2^farBit
    farExact: bool = false, // compoundOfHuge: x^n is a short decimal
    negative: bool = false, // the sign of exp's argument or of pow's y
    exponentCoefficient: u128 = 0, // pow's |y| = exponentCoefficient * 10^exponentExponent
    exponentExponent: i64 = 0,
    logBase: i64 = 0, // logOnePlus and expMinusOne: 0 (e), 2 or 10
    operandBitsAbove: i64 = 0, // logOnePlus, expMinusOne: |x| < 2^operandBitsAbove
    tenPower: i64 = 0, // logOnePlus, base 10: k > 0 when x = 10^k, else 0
};

/// approximateFloat returns x as a double, from its top word: within a part in 2^52.
fn approximateFloat(x: MultiWordFloat) f64 {
    if (x.wordCount == 0) {
        return 0;
    }
    const e = std.math.clamp(x.binaryExponent + 64 * (x.wordCount - 1), -100000, 100000);
    const v = std.math.ldexp(@as(f64, @floatFromInt(x.words[idx(x.wordCount - 1)])), @intCast(e));
    return if (x.negative) -v else v;
}

/// expMinusOneValue returns |b^x - 1| (b is e, 2 or 10, by logBase) for the decimal x =
/// (-1)^neg * c * 10^e, to within a relative 2^-(64n-30), or reports the outcomes that are
/// not a value. The subtraction loses as many bits as |b^x - 1| is below b^x, and |x| is at
/// least 2^-(64n-50) here, so the exponential runs at up to n + 1 more words.
fn expMinusOneValue(a: *WordArena, n: i64, v: *const Evaluation, ev: *EvaluationOutcome) MultiWordFloat {
    var t = floatFromDecimal(a, n, v.negative, v.baseCoefficient, v.baseExponent);
    if (v.logBase == 10) {
        t = multiplyFloats(a, n, t, ln10Float(a, n));
    } else if (v.logBase == 2) {
        t = multiplyFloats(a, n, t, ln2Float(a, n));
    }
    const top = binaryExponentAbove(t);
    if (top > 15) {
        if (t.negative) { // b^x < 2^-40000: 1 less a little
            ev.* = .justBelow;
            return ZERO_FLOAT;
        }
        ev.* = .overflow;
        return ZERO_FLOAT;
    }
    if (t.negative and -approximateFloat(t) > 0.6932 * @as(f64, @floatFromInt(64 * n - 50)) + 1) {
        // b^x = e^t is below 2^-(64n-50): |b^x - 1| is 1 less a little.
        ev.* = .justBelow;
        return ZERO_FLOAT;
    }
    if (top < -(64 * n - 31)) {
        // e^t - 1 = t (1 + t/2 + ...): t is within a relative 2^-(64n-31) of it (only 2^x - 1
        // and 10^x - 1 come here; a tiny e^x - 1 is reported as x and a bit).
        t.negative = false;
        return t;
    }
    const m = n + (if (top < 0) @divTrunc(-top + 2 + 63, 64) else 0);
    if (m != n) {
        t = floatFromDecimal(a, m, v.negative, v.baseCoefficient, v.baseExponent);
        if (v.logBase == 10) {
            t = multiplyFloats(a, m, t, ln10Float(a, m));
        } else if (v.logBase == 2) {
            t = multiplyFloats(a, m, t, ln2Float(a, m));
        }
    }
    const bx = exponential(a, m, t, ev);
    if (ev.* == .underflow) {
        ev.* = .justBelow;
    }
    if (ev.* != .value) {
        return ZERO_FLOAT;
    }
    var r = subtractFloats(a, m, bx, floatFromWord(a, m, 1));
    r.negative = false;
    return normalizeInArena(a, n, r);
}

/// runEvaluation is Go's evalRun.
fn runEvaluation(v: *const Evaluation, a: *WordArena, n: i64, ev: *EvaluationOutcome) MultiWordFloat {
    var t: MultiWordFloat = undefined;
    switch (v.kind) {
        .powerBySquaring => return integerPower(a, n, floatFromDecimal(a, n, false, v.baseCoefficient, v.baseExponent), v.power, ev),
        .compoundOfHuge => {
            if (v.farBit >= -(64 * n - 50)) {
                t = multiplyFloatByInteger(a, n, naturalLogOnePlus(a, n, v.compoundOperand), v.power);
            } else if (!v.farExact) {
                t = multiplyFloatByInteger(a, n, naturalLog(a, n, v.baseCoefficient, v.baseExponent), v.power);
            } else {
                ev.* = if (v.power < 0) .justBelow else .justAbove;
                return ZERO_FLOAT;
            }
        },
        .powerByLog => t = multiplyFloatByInteger(a, n, naturalLog(a, n, v.baseCoefficient, v.baseExponent), v.power),
        .compoundByLog => t = multiplyFloatByInteger(a, n, naturalLogOnePlus(a, n, v.compoundOperand), v.power),
        .exp => t = floatFromDecimal(a, n, v.negative, v.baseCoefficient, v.baseExponent),
        .exp10 => t = multiplyFloats(a, n, floatFromDecimal(a, n, v.negative, v.baseCoefficient, v.baseExponent), ln10Float(a, n)),
        .exp2 => t = multiplyFloats(a, n, floatFromDecimal(a, n, v.negative, v.baseCoefficient, v.baseExponent), ln2Float(a, n)),
        .log, .log2, .log10 => {
            var r = naturalLog(a, n, v.baseCoefficient, v.baseExponent);
            if (v.kind == .log10) {
                r = divideFloats(a, n, r, ln10Float(a, n));
            } else if (v.kind == .log2) {
                r = divideFloats(a, n, r, ln2Float(a, n));
            }
            r.negative = false;
            return r;
        },
        .rootn => {
            const u: u64 = @abs(v.power);
            t = divideFloatByWord(a, n, naturalLog(a, n, v.baseCoefficient, v.baseExponent), u);
            t.negative = t.negative != (v.power < 0);
        },
        .pow => t = multiplyFloats(a, n, floatFromDecimal(a, n, v.negative, v.exponentCoefficient, v.exponentExponent), naturalLog(a, n, v.baseCoefficient, v.baseExponent)),
        .logOnePlus => {
            if (v.logBase == 0 and v.operandBitsAbove < -(64 * n - 50)) {
                // ln(1 + x) = x - x^2/2 + ...: |x| and a little less for x > 0, a little more
                // for x < 0.
                ev.* = if (v.compoundOperand.negative) .justAbove else .justBelow;
                return ZERO_FLOAT;
            }
            if (@divTrunc(v.tenPower * 3321, 1000) > 64 * n - 50) {
                // log10(1 + 10^k) = k + log10(1 + 10^-k): k and a little more, the little
                // being below what n words show.
                ev.* = .justAbove;
                return ZERO_FLOAT;
            }
            var r = naturalLogOnePlus(a, n, v.compoundOperand);
            if (v.logBase == 2) {
                r = divideFloats(a, n, r, ln2Float(a, n));
            } else if (v.logBase == 10) {
                r = divideFloats(a, n, r, ln10Float(a, n));
            }
            r.negative = false;
            return r;
        },
        .expMinusOne => {
            if (v.logBase == 0 and v.operandBitsAbove < -(64 * n - 50)) {
                // e^x - 1 = x + x^2/2 + ...: |x| and a little more for x > 0, a little less
                // for x < 0.
                ev.* = if (v.negative) .justBelow else .justAbove;
                return ZERO_FLOAT;
            }
            return expMinusOneValue(a, n, v, ev);
        },
    }
    return exponential(a, n, t, ev);
}

const FAR_BINARY_EXPONENT: i64 = 1 << 17;

/// evaluateWithRisingPrecision (Go's ziv) returns the result for the positive, inexact
/// value that v computes, with the sign neg (with scale 0): the first 37 digits of the
/// value and sticky, once an evaluation is close enough to be sure of them.
fn evaluateWithRisingPrecision(neg: bool, nearIn: UnpackedDecimal, v: *const Evaluation) UnroundedResult {
    const k = DECIMAL128_DIGITS + 3;
    var near = nearIn;
    if (near.coefficient == 0) {
        near.coefficient = 1;
    }
    var store: [idx(SMALL_STORE_WORDS)]u64 = undefined;
    var a = WordArena{ .words = &store, .used = 0, .capacity = SMALL_STORE_WORDS, .spills = true };
    defer if (a.fullStore) |s| std.heap.page_allocator.free(s);
    var last = UnroundedResult{ .value = .{ .negative = neg, .coefficient = 1 }, .sticky = true };
    var n: i64 = 3;
    while (true) : (n *= 2) {
        if (STORE_WORDS_PER_PRECISION_WORD * n + STORE_SLACK_WORDS > EVALUATION_STORE_WORDS) {
            // Go doubles on to 4096 words. A value that 96 words (6144 bits) cannot
            // separate from a number of 37 digits is one in about 2^6000; the last digits
            // found are used.
            return last;
        }
        arenaReleaseToMark(&a, 0);
        a.overflowed = false;
        var ev: EvaluationOutcome = .value;
        const x = runEvaluation(v, &a, n, &ev);
        if (a.overflowed) {
            continue; // the value is not used: try a precision that fits
        }
        if (ev == .value) {
            const t = binaryExponentAbove(x);
            if (t > FAR_BINARY_EXPONENT) {
                ev = .overflow;
            } else if (t < -FAR_BINARY_EXPONENT) {
                ev = .underflow;
            }
        }
        var r = UnroundedResult{ .value = .{ .negative = neg }, .sticky = true };
        switch (ev) {
            .justAbove, .justBelow => {
                r.value.coefficient = near.coefficient;
                r.value.exponent = near.exponent;
                const j = k - decimalDigitCount128(r.value.coefficient);
                if (j > 0) {
                    r.value.coefficient = multiplyUnsigned128(r.value.coefficient, powerOfTen128(j)).v;
                    r.value.exponent -= j;
                }
                if (ev == .justBelow) {
                    r.value.coefficient -%= 1;
                }
            },
            .overflow => {
                r.value.coefficient = 1;
                r.value.exponent = FAR_EXPONENT;
            },
            .underflow => {
                r.value.coefficient = 1;
                r.value.exponent = -FAR_EXPONENT;
            },
            .value => {
                const digits = leadingDecimalDigits(&a, n, x, k);
                if (a.overflowed) {
                    continue;
                }
                last.value.coefficient = digits.c;
                last.value.exponent = clampExponent(digits.q);
                if (!digits.ok) {
                    continue;
                }
                r.value.coefficient = digits.c;
                r.value.exponent = digits.q;
            },
        }
        r.value.exponent = clampExponent(r.value.exponent);
        return r;
    }
}

// MARK: - pown and compound

const NO_NEAR = UnpackedDecimal{};

/// multiPrecisionPown128 is Go's mp_pown128: pown(x, n) = x^n for decimal128, x the
/// unpacked operand, not a NaN unless n is 0.
pub fn multiPrecisionPown128(x: UnpackedDecimal, n: i64) UnroundedResult {
    const neg = x.negative and (n & 1) != 0;
    if (n == 0) {
        return oneResult();
    }
    if (isZeroOperand(x)) {
        if (n < 0) {
            return infinityResult(neg);
        }
        return zeroResult(neg, multiplyExponent(x.exponent, n));
    }
    if (x.kind == .infinity) {
        if (n < 0) {
            return zeroResult(neg, 0);
        }
        return infinityResult(neg);
    }
    const s = stripOperandTrailingZeros(x);
    if (exactPower(s.c, s.e, n)) |p| {
        return exactResult(neg, p.N, p.exp, multiplyExponent(x.exponent, n));
    }
    const v = Evaluation{
        .kind = if (n <= MAX_POWER_BY_SQUARING and n >= -MAX_POWER_BY_SQUARING) .powerBySquaring else .powerByLog,
        .baseCoefficient = s.c,
        .baseExponent = s.e,
        .power = n,
    };
    return evaluateWithRisingPrecision(neg, NO_NEAR, &v);
}

/// multiPrecisionCompound128 is Go's mp_compound128: compound(x, n) = (1+x)^n for
/// decimal128, x the unpacked operand, not a NaN unless n is 0.
pub fn multiPrecisionCompound128(x: UnpackedDecimal, n: i64) UnroundedResult {
    if (x.kind == .nan) {
        return oneResult(); // n is 0
    }
    if (x.kind == .infinity) {
        if (x.negative) {
            return nanResult();
        }
        if (n == 0) {
            return oneResult();
        }
        if (n < 0) {
            return zeroResult(false, 0);
        }
        return infinityResult(false);
    }
    if (isZeroOperand(x) or n == 0) {
        if (x.negative and !isZeroOperand(x)) {
            const s = stripOperandTrailingZeros(x);
            if (!isBelowOne(s.c, s.e) and !isExactlyOne(s.c, s.e)) {
                return nanResult(); // x < -1, even for n = 0
            }
        }
        return oneResult();
    }
    const s = stripOperandTrailingZeros(x);
    const c = s.c;
    const e = s.e;
    if (x.negative and !isBelowOne(c, e)) {
        if (!isExactlyOne(c, e)) {
            return nanResult(); // x < -1
        }
        if (n < 0) {
            return infinityResult(false); // 0^n, a division by zero
        }
        // An exact zero: the preferred exponent floor(n * min(0, Q(x))) (IEEE 754-2019
        // 9.2.2). Go returns +0E+0 here; fixed there too.
        return zeroResult(false, multiplyExponent(@min(x.exponent, 0), n));
    }
    const b = onePlusOperand(x);
    if (b.ok) {
        if (exactPower(b.c, b.e, n)) |p| {
            return exactResult(false, p.N, p.exp, multiplyExponent(@min(x.exponent, 0), n));
        }
    }
    if (b.ok and n <= MAX_POWER_BY_SQUARING and n >= -MAX_POWER_BY_SQUARING) {
        const v = Evaluation{ .kind = .powerBySquaring, .baseCoefficient = b.c, .baseExponent = b.e, .power = n };
        return evaluateWithRisingPrecision(false, NO_NEAR, &v);
    }
    if (b.ok or e < 0) {
        const v = Evaluation{ .kind = .compoundByLog, .power = n, .compoundOperand = x };
        return evaluateWithRisingPrecision(false, NO_NEAR, &v);
    }
    // x is 10^37 or more: the result is x^n, a little more or less of it.
    const p = exactPower(c, e, n);
    const an: u64 = @abs(n);
    const bit = bitLength64(an) + 1 - 3 * (decimalDigitCount128(c) - 1 + e);
    const near = UnpackedDecimal{ .coefficient = if (p) |pp| pp.N else 0, .exponent = clampExponent(if (p) |pp| pp.exp else 0) };
    const v = Evaluation{ .kind = .compoundOfHuge, .baseCoefficient = c, .baseExponent = e, .power = n, .compoundOperand = x, .farBit = bit, .farExact = p != null };
    return evaluateWithRisingPrecision(false, near, &v);
}

// MARK: - exp, exp10, log, log10, rootn and pow

/// rootUnsigned128 (Go's rootU) returns the integer u with u^n == a, if there is one, for
/// n >= 1.
fn rootUnsigned128(a: u128, n: u64) ?u128 {
    if (n == 1 or isOneUnsigned128(a)) {
        return a;
    }
    if (n >= 128) {
        return null; // 2^128 is too large already
    }
    // The root has at most ceil(128/n) bits; find it a bit at a time.
    var u: u128 = 0;
    var b: i64 = @as(i64, @intCast(127 / n + 1)) - 1;
    while (b >= 0) : (b -= 1) {
        const t = u | (@as(u128, 1) << @intCast(b));
        const p = powerUnsigned128(t, n);
        if (p.ok and p.v <= a) {
            u = t;
        }
    }
    const p = powerUnsigned128(u, n);
    return if (p.ok and p.v == a) u else null;
}

/// divideUnsigned128ByPowerOfTen (Go's divPow10U) returns a / 10^k truncated, for k in [0,
/// 38], and whether the division is exact.
fn divideUnsigned128ByPowerOfTen(aIn: u128, kIn: i64) struct { v: u128, exact: bool } {
    var a = aIn;
    var k = kIn;
    var exact = true;
    while (k > 0) {
        const j = @min(k, 19);
        const qr = dpw.udiv128by64_pow10(highWord(a), lowWord(a), j);
        a = (@as(u128, qr.hi) << 64) | qr.lo;
        exact = exact and qr.r == 0;
        k -= j;
    }
    return .{ .v = a, .exact = exact };
}

/// floorDivide (Go's floorDiv) returns the floor of a/b.
fn floorDivide(a: i64, b: i64) i64 {
    var q = @divTrunc(a, b);
    if (@rem(a, b) != 0 and (a < 0) != (b < 0)) {
        q -= 1;
    }
    return q;
}

/// operandBitsAbove returns a b with |c * 10^e| < 2^b for c not zero: for |x| below 1 it
/// is at most a few bits above log2|x|.
fn operandBitsAbove(c: u128, e: i64) i64 {
    const s = decimalDigitCount128(c) + e; // |x| < 10^s
    if (s > 0) {
        return @min(s * 4, FAR_EXPONENT);
    }
    return @max(@divTrunc(s * 332, 100), -4 * FAR_EXPONENT) + 1; // 332/100 < log2(10)
}

/// multiPrecisionExp128 is Go's expDec: exp(x) = e^x, for a finite x other than zero.
pub fn multiPrecisionExp128(x: UnpackedDecimal) UnroundedResult {
    const s = stripOperandTrailingZeros(x);
    const v = Evaluation{ .kind = .exp, .baseCoefficient = s.c, .baseExponent = s.e, .negative = x.negative };
    return evaluateWithRisingPrecision(false, NO_NEAR, &v);
}

/// multiPrecisionExp10_128 returns 10^x, for a finite x other than zero with |x| < 10^6.
/// Not in Go: an integer x gives 1 * 10^x exactly; any other x an irrational value.
pub fn multiPrecisionExp10_128(x: UnpackedDecimal) UnroundedResult {
    const s = stripOperandTrailingZeros(x);
    if (s.e >= 0) {
        const k: i64 = @as(i64, @intCast(lowWord(s.c))) * @as(i64, @intCast(pow10_64(s.e))); // below 10^6
        return exactResult(false, 1, if (x.negative) -k else k, if (x.negative) -k else k);
    }
    const v = Evaluation{ .kind = .exp10, .baseCoefficient = s.c, .baseExponent = s.e, .negative = x.negative };
    return evaluateWithRisingPrecision(false, NO_NEAR, &v);
}

/// multiPrecisionLog128 is Go's logDec: ln(x), or log10(x) when base10, for a finite x
/// above zero.
pub fn multiPrecisionLog128(x: UnpackedDecimal, base10: bool) UnroundedResult {
    const s = stripOperandTrailingZeros(x);
    if (isOneUnsigned128(s.c) and (base10 or s.e == 0)) {
        // The logarithm of 1 is 0, and log10 of 10^e is e. No other logarithm is rational.
        return exactResult(s.e < 0, @abs(s.e), 0, 0);
    }
    const v = Evaluation{ .kind = if (base10) .log10 else .log, .baseCoefficient = s.c, .baseExponent = s.e };
    return evaluateWithRisingPrecision(isBelowOne(s.c, s.e), NO_NEAR, &v);
}

/// multiPrecisionExp2_128 returns 2^x, for a finite x that is not a whole number, with
/// |x| < 10^6 (Go's expBaseDec with base 2, whose whole numbers are pown). 2^(p/q) for q > 1
/// is irrational.
pub fn multiPrecisionExp2_128(x: UnpackedDecimal) UnroundedResult {
    const s = stripOperandTrailingZeros(x);
    const v = Evaluation{ .kind = .exp2, .baseCoefficient = s.c, .baseExponent = s.e, .negative = x.negative };
    return evaluateWithRisingPrecision(false, NO_NEAR, &v);
}

/// powerOfTwoExponent reports whether c * 10^e, c without trailing zeros, is 2^k, and returns
/// k.
fn powerOfTwoExponent(c: u128, e: i64) ?i64 {
    if (e == 0 and (c & (c -% 1)) == 0) {
        return bitLengthUnsigned128(c) - 1;
    }
    if (e < 0 and -e <= 55) { // 2^e = 5^-e * 10^e
        const p = powerUnsigned128(5, @intCast(-e));
        if (p.ok and p.v == c) {
            return e;
        }
    }
    return null;
}

/// multiPrecisionLog2_128 is Go's log2Dec, for a finite x above zero. Only a power of two,
/// 2^k, has a rational log2, k.
pub fn multiPrecisionLog2_128(x: UnpackedDecimal) UnroundedResult {
    const s = stripOperandTrailingZeros(x);
    if (powerOfTwoExponent(s.c, s.e)) |k| {
        return exactResult(k < 0, @abs(k), 0, 0);
    }
    const v = Evaluation{ .kind = .log2, .baseCoefficient = s.c, .baseExponent = s.e };
    return evaluateWithRisingPrecision(isBelowOne(s.c, s.e), NO_NEAR, &v);
}

/// multiPrecisionLogOnePlus128 returns ln(1 + x), log2(1 + x) or log10(1 + x) (base 0, 2
/// or 10), for a finite x above -1 and not zero. Not in Go. Only 1 + x = 2^k or 10^k gives
/// a rational result, k; and 1 + x is then a short decimal.
pub fn multiPrecisionLogOnePlus128(x: UnpackedDecimal, base: i64) UnroundedResult {
    if (base != 0) {
        const b = onePlusOperand(x);
        if (b.ok) {
            var k: i64 = 0;
            var exact = false;
            if (base == 10) {
                exact = isOneUnsigned128(b.c); // 10^eb, eb not 0 as x is not 0
                k = b.e;
            } else if (b.e == 0 and !isOneUnsigned128(b.c) and (b.c & (b.c -% 1)) == 0) {
                exact = true; // 2^k, k > 0
                k = bitLengthUnsigned128(b.c) - 1;
            } else if (b.e < 0 and -b.e <= 55) {
                const p = powerUnsigned128(5, @intCast(-b.e));
                exact = p.ok and p.v == b.c; // 5^-eb * 10^eb = 2^eb
                k = b.e;
            }
            if (exact) {
                return exactResult(k < 0, @abs(k), 0, 0);
            }
        }
    }
    const s = stripOperandTrailingZeros(x);
    // The number a result just above or below is: x for a tiny x (base e), k for x = 10^k
    // (base 10).
    var near = UnpackedDecimal{ .coefficient = s.c, .exponent = s.e };
    var tenPower: i64 = 0;
    if (base == 10 and !x.negative and isOneUnsigned128(s.c) and s.e > 0) {
        tenPower = s.e;
        near = .{ .coefficient = @intCast(s.e), .exponent = 0 };
    }
    const v = Evaluation{ .kind = .logOnePlus, .compoundOperand = x, .logBase = base, .operandBitsAbove = operandBitsAbove(s.c, s.e), .tenPower = tenPower };
    return evaluateWithRisingPrecision(x.negative, near, &v);
}

/// multiPrecisionExpMinusOne128 returns e^x - 1, 2^x - 1 or 10^x - 1 (base 0, 2 or 10), for
/// a finite x other than zero with |x| < 10^6 (Go's expm1Dec). Only 2^k - 1 and 10^k - 1 for
/// an integer k are rational.
pub fn multiPrecisionExpMinusOne128(x: UnpackedDecimal, base: i64) UnroundedResult {
    const base10 = base == 10;
    const s = stripOperandTrailingZeros(x);
    if (base == 2 and s.e >= 0) {
        // 2^k - 1, k = +-c * 10^e below 10^6 in size: exact when short enough. For k > 0 it is
        // 2^k - 1, odd; for k < 0 it is -(1 - 2^k) = -(10^-k - 5^-k) * 10^k, ending in a 5.
        const k: i64 = @as(i64, @intCast(lowWord(s.c))) * @as(i64, @intCast(pow10_64(s.e)));
        if (!x.negative and k <= 127) {
            const p = @as(u128, 1) << @intCast(k);
            return exactResult(false, p - 1, 0, 0);
        }
        if (x.negative and k <= 38) {
            const five = powerUnsigned128(5, @intCast(k));
            return exactResult(true, powerOfTen128(k) - five.v, -k, 0);
        }
    }
    if (base10 and s.e >= 0) {
        const k: i64 = @as(i64, @intCast(lowWord(s.c))) * @as(i64, @intCast(pow10_64(s.e))); // 0 < |k| < 10^6
        var nines = powerOfTen128(@min(k, 37)) - 1;
        if (x.negative) {
            // 10^-|k| - 1 = -(0.99...9, |k| nines)
            if (k <= 37) {
                return exactResult(true, nines, -k, -k);
            }
            nines = powerOfTen128(37) - 1;
            return .{ .value = .{ .negative = true, .coefficient = nines, .exponent = -37 }, .sticky = true };
        }
        if (k <= 37) {
            return exactResult(false, nines, 0, 0); // 99...9, k nines
        }
        return .{ .value = .{ .coefficient = nines, .exponent = clampExponent(k - 37) }, .sticky = true };
    }
    // The number a result just above or below is: x for a tiny x (base e), else 1 (b^x - 1
    // for a large negative x is -1 and a little).
    var near = NO_NEAR;
    if (base == 0 and isBelowOne(s.c, s.e)) {
        near = .{ .coefficient = s.c, .exponent = s.e };
    }
    const v = Evaluation{ .kind = .expMinusOne, .baseCoefficient = s.c, .baseExponent = s.e, .negative = x.negative, .logBase = base, .operandBitsAbove = operandBitsAbove(s.c, s.e) };
    return evaluateWithRisingPrecision(x.negative, near, &v);
}

/// multiPrecisionRootn128 is Go's rootnDec: rootn(x, n), the nth root, for a finite x
/// other than zero, n not zero, and x above zero unless n is odd.
pub fn multiPrecisionRootn128(x: UnpackedDecimal, n: i64) UnroundedResult {
    const neg = x.negative and (n & 1) != 0;
    const s = stripOperandTrailingZeros(x);
    const c = s.c;
    const e = s.e;
    const a: u64 = @abs(n);
    if (e == 0 or (a <= FAR_EXPONENT and @rem(e, @as(i64, @intCast(a))) == 0)) {
        // The root is rational only if c is an nth power and the exponent a multiple of n:
        // c has no trailing zeros, so neither has an nth power it might be.
        if (rootUnsigned128(c, if (a > 128) 128 else a)) |u| {
            const sgn: i64 = if (n < 0) -1 else 1;
            const q: i64 = if (e != 0) @divTrunc(e, @as(i64, @intCast(a))) else 0;
            if (exactPower(u, q, sgn)) |p| {
                return exactResult(neg, p.N, p.exp, floorDivide(x.exponent, n));
            }
        }
    }
    const v = Evaluation{ .kind = .rootn, .baseCoefficient = c, .baseExponent = e, .power = n };
    return evaluateWithRisingPrecision(neg, NO_NEAR, &v);
}

/// preferredPowerExponent (Go's prefPow) returns floor(y * q), the preferred exponent of
/// an exact x^y where q is the exponent of x, limited to +-farExp.
fn preferredPowerExponent(y: UnpackedDecimal, q: i64) i64 {
    const neg = y.negative != (q < 0);
    const mu = multiplyUnsigned128(y.coefficient, @abs(q));
    var m = mu.v;
    const ok = mu.fits;
    var exact = true;
    if (ok and m == 0) {
        // 0
    } else if (!ok or (y.exponent > 0 and m != 0 and (y.exponent > 7 or m >= FAR_EXPONENT))) {
        m = FAR_EXPONENT;
    } else if (y.exponent > 0) {
        m = multiplyUnsigned128(m, powerOfTen128(y.exponent)).v;
    } else if (y.exponent < -38) {
        exact = m == 0;
        m = 0;
    } else if (y.exponent < 0) {
        const dq = divideUnsigned128ByPowerOfTen(m, -y.exponent);
        m = dq.v;
        exact = dq.exact;
    }
    var v: i64 = FAR_EXPONENT;
    if (m < FAR_EXPONENT) {
        v = @intCast(m);
    }
    if (neg) {
        v = -v;
        if (!exact) {
            v -= 1;
        }
    }
    return v;
}

/// multiPrecisionPreferredPowerExponent returns floor(y * q), the preferred exponent of an
/// exact pow(x, y) or powr(x, y) for q = Q(x) (IEEE 754-2019 9.2.2), for a finite y; beyond
/// +-2^24 it is +-2^24 or so, past every exponent.
pub fn multiPrecisionPreferredPowerExponent(y: UnpackedDecimal, q: i64) i64 {
    return preferredPowerExponent(y, q);
}

/// multiPrecisionPow128 is Go's powDec, from the point where x is finite and not zero,
/// positive unless y is an integer, and y is finite, not zero, and not an integer within
/// +-2^62 (those go to pown, as in Go).
pub fn multiPrecisionPow128(x: UnpackedDecimal, y: UnpackedDecimal) UnroundedResult {
    const sx = stripOperandTrailingZeros(x);
    const sy = stripOperandTrailingZeros(y);
    const cx = sx.c;
    const ex = sx.e;
    const cy = sy.c;
    const ey = sy.e;
    const yInt = ey >= 0;
    const yOdd = ey == 0 and (lowWord(cy) & 1) != 0;
    if (yInt and ey <= 18) {
        const vm = multiplyUnsigned128(cy, powerOfTen128(ey));
        if (vm.fits and vm.v < (@as(u128, 1) << 62)) {
            const yn: i64 = @intCast(vm.v);
            return multiPrecisionPown128(x, if (y.negative) -yn else yn);
        }
    }
    const neg = x.negative and yOdd;
    const pref = preferredPowerExponent(y, x.exponent);
    if (isOneUnsigned128(cx)) {
        // x is 10^ex, and x^y is 10^(ex * y): exact if that exponent is an integer, and
        // irrational if not.
        const a: u64 = @abs(ex);
        if (a == 0) {
            return exactResult(neg, 1, 0, pref); // |x| is 1
        }
        const mu = multiplyUnsigned128(cy, a);
        var m = mu.v;
        var ok = mu.fits;
        if (ey > 0) {
            m = FAR_EXPONENT;
            ok = true;
        } else if (ey < 0) {
            ok = ok and -ey <= 38;
            if (ok) {
                const dq = divideUnsigned128ByPowerOfTen(m, -ey);
                m = dq.v;
                ok = dq.exact;
            }
        }
        if (ok) {
            var exp: i64 = FAR_EXPONENT;
            if (m < FAR_EXPONENT) {
                exp = @intCast(m);
            }
            if ((ex < 0) != y.negative) {
                exp = -exp;
            }
            return exactResult(neg, 1, exp, pref);
        }
    } else if (!yInt) {
        // y is p/q in lowest terms with q > 1 a divisor of 10^-ey, and x^y is rational only
        // if x is the qth power of a rational: cx = u^q and q divides ex. Then x^y = (u *
        // 10^(ex/q))^p.
        var v5: i64 = 0;
        var t = cy;
        while (true) : (v5 += 1) {
            const qr = divideUnsigned128ByWord(t, 5);
            if (qr.r != 0) {
                break;
            }
            t = qr.q;
        }
        const v2: i64 = @ctz(cy);
        const a = @max(-ey - v2, 0);
        const b = @max(-ey - v5, 0);
        if (a <= 6 and b <= 2) {
            var q: i64 = @as(i64, 1) << @intCast(a);
            var i: i64 = 0;
            while (i < b) : (i += 1) {
                q *= 5;
            }
            if (q <= 127 and @rem(ex, q) == 0) {
                if (rootUnsigned128(cx, @intCast(q))) |u| {
                    // p = cy / (2^(-ey-a) * 5^(-ey-b)), an exact division; -ey-a <= 127.
                    var p = cy >> @intCast(-ey - a);
                    i = -ey - b;
                    while (i > 0) : (i -= 1) {
                        p = divideUnsigned128ByWord(p, 5).q;
                    }
                    if (p <= (@as(u128, 1) << 31)) {
                        var pn: i64 = @intCast(p);
                        if (y.negative) {
                            pn = -pn;
                        }
                        if (exactPower(u, @divTrunc(ex, q), pn)) |r| {
                            return exactResult(false, r.N, r.exp, pref);
                        }
                    }
                }
            }
        }
    }
    const v = Evaluation{ .kind = .pow, .baseCoefficient = cx, .baseExponent = ex, .negative = y.negative, .exponentCoefficient = cy, .exponentExponent = ey };
    return evaluateWithRisingPrecision(neg, NO_NEAR, &v);
}

// MARK: - To and from decimal128

/// unpackedFromD128 returns the finite or infinite x unpacked.
pub fn unpackedFromD128(x: D128) UnpackedDecimal {
    if (d.d128_isInfinite(x)) {
        return .{ .kind = .infinity, .negative = d.d128_signFlag(x) };
    }
    return .{ .negative = d.d128_signFlag(x), .coefficient = d.d128_u128(x).v, .exponent = d.d128_qExp(x) };
}

/// roundUnroundedResult_ctxnull rounds a finite r into decimal128 with the rounding
/// direction, raising inexact, overflow and underflow as they apply. r carries 37 digits
/// and sticky when inexact, so the rounding drops at least three digits and the fraction
/// below the last only breaks a tie among them.
pub fn roundUnroundedResult_ctxnull(r: UnroundedResult, rounding: Round, ctxnull: ?*Context) D128 {
    return finalize.finalize_128_ctxnull(r.value.negative, r.value.exponent, U128{ .v = r.value.coefficient }, if (r.sticky) residue.RESIDUE_LT_HALF else residue.RESIDUE_EXACT, rounding, ctxnull);
}
