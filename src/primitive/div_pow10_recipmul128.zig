//! Single reciprocal-multiply kernel for x / 10^pow10 (128-bit dividend),
//! pow10 1..38: one 128×128→256 multiply plus a shift, uniform across the whole
//! range. Backs the Core divPow10 dispatch for pow10 >= 2 (pow10 == 1 keeps the
//! divide-by-10 magic). Native u128 (§4.6, D-Z2).
//!
//! M = ceil(2^S / 5^k) with S = S128 + 128: multiplying the 2^(k-1)-stripped
//! dividend by M and shifting right by S yields 2·(x / 10^k) — stripping one bit
//! short of 2^k deliberately keeps the half-ulp bit as the LSB. Both tables are
//! 1-based (index 0 unused).

const std = @import("std");
const Quot128Residue = @import("quot128_residue.zig").Quot128Residue;
const residue = @import("residue.zig");
const U128 = @import("u128.zig").U128;
const mul_256_128x128 = @import("u256_mul.zig").mul_256_128x128;
const impossible = @import("../verify.zig").impossible;

const RMP10_128_M = [39]u128{
    0, // index 0 unused (pow10 is 1-based)
    272225893536750770770699685945414569165,
    54445178707350154154139937189082913833,
    87112285931760246646623899502532662133,
    69689828745408197317299119602026129707,
    27875931498163278926919647840810451883,
    5575186299632655785383929568162090377,
    2230074519853062314153571827264836151,
    1784059615882449851322857461811868921,
    1427247692705959881058285969449495137,
    570899077082383952423314387779798055,
    114179815416476790484662877555959611,
    91343852333181432387730302044767689,
    73075081866545145910184241635814151,
    29230032746618058364073696654325661,
    23384026197294446691258957323460529,
    2338402619729444669125895732346053,
    3741444191567111470601433171753685,
    748288838313422294120286634350737,
    2394524282602951341184917229922359,
    59863107065073783529622930748059,
    191561942608236107294793378393789,
    153249554086588885835834702715031,
    61299821634635554334333881086013,
    24519928653854221733733552434405,
    4903985730770844346746710486881,
    3923188584616675477397368389505,
    784637716923335095479473677901,
    627710173538668076383578942321,
    502168138830934461106863153857,
    803469022129495137770981046171,
    321387608851798055108392418469,
    32138760885179805510839241847,
    51422017416287688817342786955,
    10284403483257537763468557391,
    8227522786606030210774845913,
    13164036458569648337239753461,
    5265614583427859334895901385,
    1053122916685571866979180277,
};

const RMP10_128_S128 = [39]u8{
    0,  2,  2,  5,  7,  8,  8,  9,  11, 13, 14, 14, 16, 18, 19, 21, 20, 23, 23, 27, 24, 28, 30, 31, 32, 32,
    34, 34, 36, 38, 41, 42, 41, 44, 44, 46, 49, 50, 50,
};

pub fn divPow10_q128res_128_recipmul(xDw0: i64, xDw1: i64, pow10: i64) Quot128Residue {
    if ((pow10 > 0) and (pow10 <= 38)) {
        const m = RMP10_128_M[@intCast(pow10)];
        const s128: u7 = @intCast(RMP10_128_S128[@intCast(pow10)]); // = S - 128

        const x: u128 = (@as(u128, @as(u64, @bitCast(xDw1))) << 64) | @as(u128, @as(u64, @bitCast(xDw0)));

        // Strip k-1 low bits (the 2^(k-1) factor of 10^k); track them as sticky.
        const strip: u7 = @intCast(pow10 - 1);
        const dividend_alfa = x >> strip;
        const alfa_mask = (@as(u128, 1) << strip) - 1;
        const sticky_alfa = (x & alfa_mask) != 0;

        // Multiply the stripped dividend by the 5^k reciprocal → 256-bit product.
        const p = mul_256_128x128(
            @bitCast(@as(u64, @truncate(dividend_alfa))),
            @bitCast(@as(u64, @truncate(dividend_alfa >> 64))),
            @bitCast(@as(u64, @truncate(m))),
            @bitCast(@as(u64, @truncate(m >> 64))),
        );
        const p_high = p.hi();
        const p_low = p.lo();

        // quotPlusRound = prod >> S; q = quotPlusRound >> 1; round bit is the LSB.
        const quot_plus_round = p_high >> s128;
        const q = quot_plus_round >> 1;
        const round_bit = (quot_plus_round & 1) != 0;

        // stickyBeta = (prod mod 2^S) >= M, without a 256-bit compare.
        const high_frac = p_high & ((@as(u128, 1) << s128) - 1);
        const sticky_beta = (high_frac != 0) or (p_low >= m);

        const sticky = sticky_alfa or sticky_beta;

        const res: residue.Residue = if (round_bit and sticky)
            residue.RESIDUE_GT_HALF
        else if (round_bit)
            residue.RESIDUE_HALF
        else if (sticky)
            residue.RESIDUE_LT_HALF
        else
            residue.RESIDUE_EXACT;

        return Quot128Residue.from_quot(U128{ .v = q }, res);
    }
    impossible("why am I here?");
}

const expectEqual = std.testing.expectEqual;

fn checkExact(x: u128, pow10: i64) !void {
    const r = divPow10_q128res_128_recipmul(
        @bitCast(@as(u64, @truncate(x))),
        @bitCast(@as(u64, @truncate(x >> 64))),
        pow10,
    );
    const q = (@as(u128, @as(u64, @bitCast(r.quotDw1))) << 64) | @as(u128, @as(u64, @bitCast(r.quotDw0)));
    const divisor = std.math.pow(u128, 10, @intCast(pow10));
    try expectEqual(x / divisor, q);
    const rem = x % divisor;
    const expected: residue.Residue = if (rem == 0)
        residue.RESIDUE_EXACT
    else if (2 * rem < divisor)
        residue.RESIDUE_LT_HALF
    else if (2 * rem == divisor)
        residue.RESIDUE_HALF
    else
        residue.RESIDUE_GT_HALF;
    try expectEqual(expected, r.residue);
}

test "recipmul128 quotient and residue vs reference" {
    try checkExact(123456789012345678, 2);
    try checkExact(999999999999999999, 5);
    try checkExact((@as(u128, 1) << 120) + 7, 38);
    try checkExact(500, 3); // exact half: 500/1000
    try checkExact(1500, 3); // half again
    var p: i64 = 1;
    while (p <= 38) : (p += 1) {
        try checkExact((@as(u128, 1) << 127) - 1, p);
        try checkExact(std.math.pow(u128, 10, 34), p);
    }
}
