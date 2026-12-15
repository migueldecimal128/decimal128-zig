//! U320 primitives (D48ZigWorkOrder.md Phase 1, Z-11): Swift's ten TestU320
//! tests with the same SplitMix seeds and draw order, so failure counts compare
//! across ports. The oracle is native `u1024` arithmetic (no bigint dependency).
//! Each check counts a failure, as Swift's `#expect`; a test fails at the end
//! with the count. Plus the fixed-k recipmul entries against the general kernel
//! and mul_320_320x64.

const std = @import("std");
const residue = @import("../primitive/residue.zig");
const Residue = residue.Residue;
const u320m = @import("../primitive/u320.zig");
const U192 = u320m.U192;
const U320 = u320m.U320;
const mulm = @import("../primitive/u320_mul.zig");
const pow10m = @import("../primitive/u320_pow10.zig");
const recip = @import("../primitive/div_pow10_recipmul320.zig");
const divmg = @import("../primitive/u320_div_mg.zig");
const isqrtm = @import("../primitive/u320_isqrt.zig");

const BI = u1024;
const ONE: BI = 1;

/// Deterministic test RNG (SplitMix64), as Swift's.
const SplitMix = struct {
    state: u64,
    fn init(seed: u64) SplitMix {
        return .{ .state = seed };
    }
    fn next(self: *SplitMix) u64 {
        self.state +%= 0x9E37_79B9_7F4A_7C15;
        var z = self.state;
        z = (z ^ (z >> 30)) *% 0xBF58_476D_1CE4_E5B9;
        z = (z ^ (z >> 27)) *% 0x94D0_49BB_1331_11EB;
        return z ^ (z >> 31);
    }
};

/// Failure counter: Swift's `#expect` semantics (count, keep going).
const Checks = struct {
    failures: usize = 0,
    fn expect(self: *Checks, ok: bool) void {
        if (!ok) self.failures += 1;
    }
    fn done(self: Checks, name: []const u8) !void {
        if (self.failures != 0) {
            std.debug.print("\n{s}: {d} failed checks\n", .{ name, self.failures });
            return error.TestFailures;
        }
    }
};

fn ten(k: i64) BI {
    return std.math.pow(BI, 10, @intCast(k));
}
fn bitLen(x: BI) i64 {
    return 1024 - @as(i64, @clz(x));
}
fn bi(x: U320) BI {
    return x.v;
}
fn bi192(x: U192) BI {
    return x.v;
}
fn toU320(x: BI) U320 {
    std.debug.assert(bitLen(x) <= 320);
    return .{ .v = @intCast(x) };
}
fn toU192(x: BI) U192 {
    std.debug.assert(bitLen(x) <= 192);
    return .{ .v = @intCast(x) };
}
fn shl(x: BI, n: i64) BI {
    return x << @intCast(n);
}
fn shr(x: BI, n: i64) BI {
    return x >> @intCast(n);
}
fn pow2(n: i64) BI {
    return ONE << @intCast(n);
}

/// A uniformly random value of exactly `bits` bits (bits >= 1), or 0 for bits 0.
fn randomBits(rng: *SplitMix, bits: i64) BI {
    if (bits == 0) return 0;
    var r: BI = 0;
    var have: i64 = 0;
    while (have < bits) {
        r = (r << 64) + rng.next();
        have += 64;
    }
    r = shr(r, have - bits);
    return if (r < pow2(bits - 1)) r + pow2(bits - 1) else r;
}

/// A random value below `max` (max > 0).
fn randomBelow(rng: *SplitMix, max: BI) BI {
    return randomBits(rng, bitLen(max) + 64) % max;
}

fn expectedResidue(r: BI, d: BI) Residue {
    if (r == 0) return residue.RESIDUE_EXACT;
    const t = r << 1;
    return if (t < d) residue.RESIDUE_LT_HALF else if (t == d) residue.RESIDUE_HALF else residue.RESIDUE_GT_HALF;
}

fn cmpSign(a: BI, b: BI) i64 {
    return if (a < b) -1 else if (a == b) 0 else 1;
}

const POW10_96: BI = std.math.pow(BI, 10, 96);
const TWO320: BI = ONE << 320;

// MARK: arithmetic

test "addSubShiftsCompare" {
    var c = Checks{};
    var rng = SplitMix.init(1);
    for (0..5000) |_| {
        const ba: i64 = @intCast(rng.next() % 320);
        const a = randomBits(&rng, ba);
        const bb: i64 = @intCast(rng.next() % 320);
        const b = randomBits(&rng, bb);
        const hi = if (a >= b) a else b;
        const lo = if (a >= b) b else a;
        if (hi + lo < TWO320) c.expect(bi(u320m.add_320_320x320(toU320(hi), toU320(lo))) == hi + lo);
        c.expect(bi(u320m.sub_320_320x320(toU320(hi), toU320(lo))) == hi - lo);
        c.expect(u320m.cmp_int_320x320(toU320(a), toU320(b)) == cmpSign(a, b));
        c.expect(u320m.bitLen_int_320(toU320(a)) == bitLen(a));
        const n: i64 = @intCast(rng.next() % 320);
        c.expect(bi(u320m.shr_320_320(toU320(a), n)) == shr(a, n));
        if (bitLen(a) + n <= 320) c.expect(bi(u320m.shl_320_320(toU320(a), n)) == shl(a, n));
        const low: i64 = @intCast(rng.next() % 321);
        c.expect(u320m.lowBitsNonZero_320(toU320(a), low) == (((a % pow2(low)) != 0) and (low > 0)));
    }
    try c.done("addSubShiftsCompare");
}

test "multiplies" {
    var c = Checks{};
    var rng = SplitMix.init(2);
    const all1 = pow2(160) - 1;
    const all1w = TWO320 - 1;
    const Pair = struct { a: BI, b: BI };
    var pairs: [4003]Pair = undefined;
    pairs[0] = .{ .a = all1, .b = all1 };
    pairs[1] = .{ .a = 0, .b = all1 };
    pairs[2] = .{ .a = 1, .b = all1 };
    for (3..4003) |i| {
        const ba: i64 = @intCast(rng.next() % 161);
        const a = randomBits(&rng, ba);
        const bb: i64 = @intCast(rng.next() % 161);
        pairs[i] = .{ .a = a, .b = randomBits(&rng, bb) };
    }
    for (pairs) |p| c.expect(bi(mulm.mul_320_192x192(toU192(p.a), toU192(p.b))) == p.a * p.b);
    var wide: [4003]Pair = undefined;
    wide[0] = .{ .a = all1w, .b = all1w };
    wide[1] = .{ .a = all1w, .b = 1 };
    wide[2] = .{ .a = 0, .b = all1w };
    for (3..4003) |i| {
        const ba: i64 = @intCast(rng.next() % 321);
        const a = randomBits(&rng, ba);
        const bb: i64 = @intCast(rng.next() % 321);
        wide[i] = .{ .a = a, .b = randomBits(&rng, bb) };
    }
    for (wide) |p| {
        const r = mulm.mulWide_640_320x320(toU320(p.a), toU320(p.b));
        c.expect((bi(r.hi) << 320) + bi(r.lo) == p.a * p.b);
    }
    try c.done("multiplies");
    try mul320x64();
}

// MARK: powers of ten (Z-3), every k

test "mulPow10EveryKAndWidthClass" {
    var c = Checks{};
    var rng = SplitMix.init(3);
    var k: i64 = 0;
    while (k <= 96) : (k += 1) {
        const p = ten(k);
        c.expect(bi(mulm.mulPow10_320(U320.fromDw0(1), k)) == p);
        // The largest x whose product still fits, and random x below it, of
        // every limb length that fits.
        const maxX = (TWO320 - 1) / p;
        var xs: [80]BI = undefined;
        var nx: usize = 0;
        for ([_]BI{ 0, 1, maxX, maxX / 10 }) |x| {
            xs[nx] = x;
            nx += 1;
        }
        for (0..60) |_| {
            xs[nx] = randomBelow(&rng, maxX + 1);
            nx += 1;
        }
        for ([_]i64{ 1, 63, 64, 65, 127, 128, 129, 160, 191, 192, 193, 255, 256, 257 }) |bits| {
            if (bits > bitLen(maxX)) continue;
            const x = randomBits(&rng, bits);
            if (x <= maxX) {
                xs[nx] = x;
                nx += 1;
            }
        }
        for (xs[0..nx]) |x| c.expect(bi(mulm.mulPow10_320(toU320(x), k)) == x * p);
    }
    try c.done("mulPow10EveryKAndWidthClass");
}

test "digitLenAndComparesEveryK" {
    var c = Checks{};
    var rng = SplitMix.init(4);
    c.expect(pow10m.digitLen_320(U320.zero()) == 0);
    var k: i64 = 0;
    while (k <= 96) : (k += 1) {
        const p = ten(k);
        c.expect(pow10m.digitLen_320(toU320(p)) == k + 1);
        if (k > 0) c.expect(pow10m.digitLen_320(toU320(p - 1)) == k);
        c.expect(pow10m.cmp_int_320_pow10(toU320(p), k) == 0);
        c.expect(pow10m.cmp_int_320_pow10(toU320(p + 1), k) == 1);
        if (k > 0) c.expect(pow10m.cmp_int_320_pow10(toU320(p - 1), k) == -1);
        // A value above 10^k whose extra width sits in limbs 10^k doesn't use.
        for ([_]i64{ 65, 129, 193, 257, 320 }) |bits| {
            if (bits > bitLen(p)) c.expect(pow10m.cmp_int_320_pow10(toU320(randomBits(&rng, bits)), k) == 1);
        }
    }
    var buf: [400]u8 = undefined;
    for (0..5000) |_| {
        const bits: i64 = @intCast(rng.next() % 321);
        const x = randomBits(&rng, bits);
        const want: i64 = if (x == 0) 0 else @intCast((std.fmt.bufPrint(&buf, "{d}", .{x}) catch unreachable).len);
        c.expect(pow10m.digitLen_320(toU320(x)) == want);
    }
    c.expect(pow10m.digitLen_320(toU320(TWO320 - 1)) == 97);
    try c.done("digitLenAndComparesEveryK");
}

test "residuesAgainstPow10AndDivisor" {
    var c = Checks{};
    var rng = SplitMix.init(5);
    var p: i64 = 0;
    while (p <= 48) : (p += 1) {
        const d = ten(p);
        var rems: [56]BI = undefined;
        var nr: usize = 0;
        rems[0] = 0;
        rems[1] = d - 1;
        nr = 2;
        if (p > 0) {
            const half = d / 2;
            for ([_]BI{ 1, half - 1, half, half + 1 }) |r| {
                rems[nr] = r;
                nr += 1;
            }
        }
        for (0..50) |_| {
            rems[nr] = randomBelow(&rng, d);
            nr += 1;
        }
        for (rems[0..nr]) |r| {
            if (r < d) c.expect(pow10m.residueFromRemainderPow10_320(toU320(r), p) == expectedResidue(r, d));
        }
    }
    for (0..5000) |_| {
        const bits: i64 = @intCast(rng.next() % 318 + 1);
        const d = randomBits(&rng, bits);
        var r = randomBelow(&rng, d);
        if (rng.next() % 4 == 0) r = d / 2;
        c.expect(pow10m.residueFromRemainderDivisor_320(toU320(r), toU320(d)) == expectedResidue(r, d));
    }
    try c.done("residuesAgainstPow10AndDivisor");
}

// MARK: recipmul divPow10-320

fn checkDivPow10(c: *Checks, x: BI, k: i64) void {
    const g = recip.divPow10_q320res_320_recipmul(toU320(x), k);
    const d = ten(k);
    c.expect(bi(g.quot()) == x / d);
    c.expect(g.residue == expectedResidue(x % d, d));
}

test "recipmulBoundaryAndRandomEveryK" {
    var c = Checks{};
    var rng = SplitMix.init(6);
    const xHi = POW10_96 - 1;
    var k: i64 = 1;
    while (k <= 96) : (k += 1) {
        const d = ten(k);
        const half = d / 2;
        var xs: [410]BI = undefined;
        var nx: usize = 0;
        for ([_]BI{ 0, 1, d - 1, d, d + 1, half, half + 1, xHi, xHi - 1, xHi - half }) |x| {
            xs[nx] = x;
            nx += 1;
        }
        for (0..40) |_| {
            const b = randomBelow(&rng, ten(96 - k));
            for ([_]BI{ b * d, b * d + half, b * d + half - 1, b * d + half + 1, b * d + d - 1 }) |x| {
                xs[nx] = x;
                nx += 1;
            }
        }
        for (0..200) |_| {
            xs[nx] = randomBelow(&rng, POW10_96);
            nx += 1;
        }
        for (xs[0..nx]) |x| {
            if (x <= xHi) checkDivPow10(&c, x, k);
        }
    }
    try c.done("recipmulBoundaryAndRandomEveryK");
    try fixedKEntriesEqualGeneralKernel();
}

// A remainder of 2^j, j < k - 1, lies wholly in the bits the kernel strips, so
// only the sticky bit distinguishes it from an exact quotient.
test "recipmulStrippedBitsSticky" {
    var c = Checks{};
    var k: i64 = 2;
    while (k <= 96) : (k += 1) {
        const d = ten(k);
        for ([_]BI{ 0, 1, 7, 12345 }) |cf| {
            const base = cf * d;
            var j: i64 = 0;
            while (j < k - 1) : (j += 1) {
                const x = base + pow2(j);
                if (x >= POW10_96) continue;
                checkDivPow10(&c, x, k);
            }
        }
    }
    try c.done("recipmulStrippedBitsSticky");
}

test "divPow10Wrappers" {
    var c = Checks{};
    const x = toU320(ten(96) - 1);
    c.expect(recip.divPow10_q320res(x, 0).quot().v == x.v);
    c.expect(recip.divPow10_q320res(x, 0).residue == residue.RESIDUE_EXACT);
    const far = recip.divPow10_checked_q320res(x, 200);
    c.expect(far.quot().isZero() and (far.residue == residue.RESIDUE_LT_HALF));
    c.expect(recip.divPow10_checked_q320res(U320.zero(), 200).residue == residue.RESIDUE_EXACT);
    c.expect(recip.divPow10_checked_q320res(x, 96).residue == residue.RESIDUE_GT_HALF);
    c.expect(recip.divPow10_q320res(toU320(1250), 2).residue == residue.RESIDUE_HALF);
    try c.done("divPow10Wrappers");
}

// MARK: 320 ÷ 160 MG divide

fn checkDiv(c: *Checks, x: BI, y: BI) void {
    const g = divmg.divRem_320_160_mg(toU320(x), toU192(y));
    c.expect(bi(g.quot()) == x / y);
    c.expect(bi192(g.rem()) == x % y);
}

test "divRem320_160Random" {
    var c = Checks{};
    var rng = SplitMix.init(160);
    const ones = [_]u64{ 0, 1, std.math.maxInt(u64), std.math.maxInt(u64) - 1, 1 << 63 };
    for (0..6000) |_| {
        const bits: i64 = @intCast(rng.next() % 160 + 1);
        // randomBits sets the top bit, so every y is exactly `bits` wide.
        const y = randomBits(&rng, bits);
        // Quotients with all-ones / boundary limbs drive the add-back and the
        // n2:n1 == d1:d0 paths.
        var qv: BI = 0;
        for (0..5) |_| {
            const l: u64 = if (rng.next() & 1 == 0) ones[@intCast(rng.next() % ones.len)] else rng.next();
            qv = (qv << 64) + l;
        }
        const r = randomBelow(&rng, y);
        const prod = qv * y + r;
        if (prod < TWO320) checkDiv(&c, prod, y);
        const bx: i64 = @intCast(rng.next() % 320 + 1);
        checkDiv(&c, randomBits(&rng, bx), y);
        const bq: i64 = @intCast(rng.next() % 160 + 1);
        const exact = y * randomBits(&rng, bq);
        if (exact < TWO320) checkDiv(&c, exact, y);
    }
    checkDiv(&c, TWO320 - 1, pow2(160) - 1);
    checkDiv(&c, TWO320 - 1, 1);
    checkDiv(&c, 0, 7);
    try c.done("divRem320_160Random");
}

// The add-back and the n2:n1 == d1:d0 paths need a three-limb divisor (129-160
// bits) and numerators random inputs reach with probability ~2^-63, so build
// them in normalized space: yn has its top bit set and `shift` zero low bits.
test "divRem320_160AddBackAndAllOnesLimb" {
    var c = Checks{};
    var rng = SplitMix.init(3);
    const two64 = pow2(64);
    var addBack: usize = 0;
    var allOnes: usize = 0;
    for (0..20000) |t| {
        const bits: i64 = 129 + @as(i64, @intCast(rng.next() % 32));
        const shift = 192 - bits; // 32..63
        var yn = randomBits(&rng, 192); // top bit set
        yn = yn - (yn % pow2(shift)); // clear the low `shift` bits
        const y = shr(yn, shift);
        const top = yn - (yn % two64); // the two limbs DIV3BY2 sees
        var xn: BI = undefined;
        if (t % 2 == 0) {
            // Exact multiple of the top limbs + a small tail: the estimate is
            // one too large once the low limb is subtracted.
            const qr = randomBits(&rng, 128);
            const q = shr(qr, @intCast(rng.next() % 64));
            xn = q * top + rng.next();
            addBack += 1;
        } else {
            // Remainder = yn - eps (eps below the low limb) brought down one
            // limb: its top two limbs equal the divisor's.
            const lowLimb = yn % two64;
            const epsRange = shr(lowLimb, shift);
            const eps = shl(if (epsRange > 0) randomBelow(&rng, epsRange) else 0, shift);
            const n1 = rng.next();
            const n2 = rng.next() & 0xFF;
            xn = shl(yn - eps, 64) + n1 + @as(BI, n2) * shl(yn, 128);
            allOnes += 1;
        }
        xn = xn - (xn % pow2(shift)); // clear the low `shift` bits
        const xs = shr(xn, shift);
        if (xs >= TWO320) continue;
        checkDiv(&c, xs, y);
    }
    c.expect((addBack > 0) and (allOnes > 0));
    try c.done("divRem320_160AddBackAndAllOnesLimb");
}

// MARK: isqrt_320

fn checkSqrt(c: *Checks, r: BI) void {
    const s = bi192(isqrtm.isqrt_320(toU320(r)));
    c.expect(s * s <= r);
    c.expect((s + 1) * (s + 1) > r);
}

test "isqrt320" {
    var c = Checks{};
    var rng = SplitMix.init(96);
    for (0..5000) |i| {
        const bits: i64 = @intCast(rng.next() % 320 + 1);
        checkSqrt(&c, randomBits(&rng, bits));
        // Perfect squares and their neighbours.
        const s = shr(randomBits(&rng, 160), @intCast(i % 160));
        const sq = s * s;
        c.expect(bi192(isqrtm.isqrt_320(toU320(sq))) == s);
        if (sq > 0) c.expect(bi192(isqrtm.isqrt_320(toU320(sq - 1))) == s - 1);
        c.expect(bi192(isqrtm.isqrt_320(toU320(sq + (s << 1)))) == s);
    }
    for ([_]BI{ 0, 1, 2, 3, 4, POW10_96 - 1, TWO320 - 1, pow2(128) - 1, pow2(128) }) |r| checkSqrt(&c, r);
    try c.done("isqrt320");
}

// MARK: - Zig-only kernels, checked inside the matching Swift tests

/// The fixed-k recipmul entries (k = 1, 47, 48) equal the general kernel.
fn fixedKEntriesEqualGeneralKernel() !void {
    var c = Checks{};
    var rng = SplitMix.init(48);
    const xHi = POW10_96 - 1;
    for (0..20000) |i| {
        const x: BI = switch (i) {
            0 => 0,
            1 => xHi,
            2 => ten(48),
            3 => ten(48) - 1,
            4 => ten(47) / 2,
            else => randomBelow(&rng, POW10_96),
        };
        const u = toU320(x);
        const g48 = recip.divPow10_q320res_320_recipmul(u, 48);
        const f48 = recip.divPow10_q320res_320_recipmul_48(u);
        c.expect((g48.quot().v == f48.quot().v) and (g48.residue == f48.residue));
        const g47 = recip.divPow10_q320res_320_recipmul(u, 47);
        const f47 = recip.divPow10_q320res_320_recipmul_47(u);
        c.expect((g47.quot().v == f47.quot().v) and (g47.residue == f47.residue));
        const g1 = recip.divPow10_q320res_320_recipmul(u, 1);
        const f1 = recip.divPow10_q320res_320_recipmul_1(u);
        c.expect((g1.quot().v == f1.quot().v) and (g1.residue == f1.residue));
        c.expect((bi(f48.quot()) == x / ten(48)) and (f48.residue == expectedResidue(x % ten(48), ten(48))));
    }
    try c.done("fixedK");
}

/// mul_320_320x64 against the oracle.
fn mul320x64() !void {
    var c = Checks{};
    var rng = SplitMix.init(64);
    for (0..5000) |_| {
        const y = rng.next();
        const bits: i64 = @intCast(rng.next() % 257);
        const x = randomBits(&rng, bits);
        if (x * y < TWO320) c.expect(bi(mulm.mul_320_320x64(toU320(x), @bitCast(y))) == x * y);
    }
    c.expect(bi(mulm.mul_320_320x64(toU320(TWO320 - 1), 1)) == TWO320 - 1);
    c.expect(bi(mulm.mul_320_320x64(toU320(TWO320 - 1), 0)) == 0);
    try c.done("mul_320_320x64");
}
