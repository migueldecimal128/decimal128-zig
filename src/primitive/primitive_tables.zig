//! Shared read-only power-of-ten table (PrimitiveLayer.md §4.5, D16). 10^0..10^77
//! is held in one `[128]u128` store laid out in two regions:
//!   • 10^0 .. 10^38  → one u128 each, at index p                  (0..38)
//!   • 10^39 .. 10^77 → a (lo128, hi128) pair per U256 value,      (39..116)
//!                      at index POW10_QUAD_BASE + ((p - 39) << 1)
//! 117 entries round up to 128 so a single `& 0x7F` (POW10_BCE) on any index
//! proves it in-bounds. Native `u128` is 16-byte aligned, so a whole element
//! loads as a single 128-bit access. The 5^0..5^13 row lives in a small separate
//! `i64` store (POW5_64). Core reads only the dword surface (pow10_128_dw0/_dw1,
//! pow10_256_dw0..3, pow5_64); Primitive composes whole values from those.
//! SWIFT-PARITY: matches the Swift port's native-u128 storage.

const std = @import("std");
const U128 = @import("u128.zig").U128;
const cmp_int_128x128 = @import("u128_arith.zig").cmp_int_128x128;
const verify = @import("../verify.zig").verify;

pub const MASK16L: u64 = 0x0000_0000_0000_FFFF;
pub const MASK32L: u64 = 0x0000_0000_FFFF_FFFF;
pub const MASK48L: u64 = 0x0000_FFFF_FFFF_FFFF;
pub const MASK54L: u64 = 0x003F_FFFF_FFFF_FFFF;

// Whole-table BCE mask: the store is 128 elements, so masking any index with
// 0x7F proves 0 <= idx < 128. Valid indices never exceed 116, so it is a no-op.
pub const POW10_BCE: i64 = 0x7F;

// Index where the U256 (lo128, hi128) pair region begins: right after the 39
// single-u128 entries for 10^0..10^38.
pub const POW10_QUAD_BASE: i64 = 39;

// BCE mask for the 16-element POW5_64 store (5^0..5^13).
pub const POW5_BCE: i64 = 0xF;

// zig fmt: off
pub const POW10 = [128]u128{
    // Region A: 10^0..10^38, one u128 per value at index p
    1,
    10,
    100,
    1000,
    10000,
    100000,
    1000000,
    10000000,
    100000000,
    1000000000,
    10000000000,
    100000000000,
    1000000000000,
    10000000000000,
    100000000000000,
    1000000000000000,
    10000000000000000,
    100000000000000000,
    1000000000000000000,
    10000000000000000000,
    100000000000000000000,
    1000000000000000000000,
    10000000000000000000000,
    100000000000000000000000,
    1000000000000000000000000,
    10000000000000000000000000,
    100000000000000000000000000,
    1000000000000000000000000000,
    10000000000000000000000000000,
    100000000000000000000000000000,
    1000000000000000000000000000000,
    10000000000000000000000000000000,
    100000000000000000000000000000000,
    1000000000000000000000000000000000,
    10000000000000000000000000000000000,
    100000000000000000000000000000000000,
    1000000000000000000000000000000000000,
    10000000000000000000000000000000000000,
    100000000000000000000000000000000000000,
    // Region B: 10^39..10^77 as (lo128, hi128) pairs
    319435266158123073073250785136463577088, 2,
    131811359292784559562136384478721867776, 29,
    297266492165030205231240022491914043392, 293,
    250405986282794344605403365464994742272, 2938,
    122083294381374201810411402627569942528, 29387,
    199985843050926627713990203980394790912, 293873,
    298446595904573959823029002645106851840, 2938735,
    262207023678231890523293166996922826752, 29387358,
    240093668335749660989309417946850787328, 293873587,
    18960114910927365649471927446130393088, 2938735877,
    189601149109273656494719274461303930880, 29387358770,
    194599656488044247630319707454198251520, 293873587705,
    244584730275750158986324037383141457920, 2938735877055,
    63870734310932345619618121809037099008, 29387358770557,
    298424976188384992732806610658602778624, 293873587705571,
    261990826516342219621069247131882094592, 2938735877055718,
    237931696716852951967070219296443465728, 29387358770557187,
    337622765642898738890454548373825388544, 293873587705571876,
    313686354140541217734174016852339982336, 2938735877055718769,
    74322239116966006171368701637485920256, 29387358770557187699,
    62657657327783134786937801511322779648, 293873587705571876992,
    286294206356892884406003407681459585024, 2938735877055718769921,
    140683128201421136353037217360450158592, 29387358770557187699218,
    45701814330457509676873743877428740096, 293873587705571876992184,
    116735776383636633305362831342519189504, 2938735877055718769921841,
    146510663073550942663504491129887260672, 29387358770557187699218413,
    103977163051755572781546481571799760896, 293873587705571876992184134,
    18924529754740337425340993422692974592, 2938735877055718769921841343,
    189245297547403374253409934226929745920, 29387358770557187699218413430,
    191041140869341425217226305110456401920, 293873587705571876992184134305,
    208999574088721934855390013945722961920, 2938735877055718769921841343055,
    48301539361588567773652494866620350464, 29387358770557187699218413430556,
    142733026694947214273150341234435293184, 293873587705571876992184134305561,
    66200799265718288878004982617280086016, 2938735877055718769921841343055614,
    321725625736244425316675218741032648704, 29387358770557187699218413430556141,
    154714955073998081996380720524412583936, 293873587705571876992184134305561419,
    186020083056226966110308775517052993536, 2938735877055718769921841343055614194,
    158788995957577343786214718011688878080, 29387358770557187699218413430556141945,
    226760491892019584008648750389815934976, 293873587705571876992184134305561419454,
    // padding to 128 (POW10_BCE)
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
};

pub const POW5_64 = [16]i64{
    1,
    5,
    25,
    125,
    625,
    3125,
    15625,
    78125,
    390625,
    1953125,
    9765625,
    48828125,
    244140625,
    1220703125,
    0, 0, // padding to 16 (POW5_BCE)
};

// The 128-bit exact-remainder Barrett pow10 unit divides by 10^k for k in
// 1..BARRETT_POW10_MAX (D20).
pub const BARRETT_POW10_MAX: i64 = 13;

// Barrett reciprocals mu[i] = floor(2^64 / 5^i) for i in 1..13; mu[0] unused.
pub const BARRETT_POW5_MU = [14]i64{
    0,
    0x3333_3333_3333_3333,
    0x0A3D_70A3_D70A_3D70,
    0x020C_49BA_5E35_3F7C,
    0x0068_DB8B_AC71_0CB2,
    0x0014_F8B5_88E3_68F0,
    0x0004_31BD_E82D_7B63,
    0x0000_D6BF_94D5_E57A,
    0x0000_2AF3_1DC4_6118,
    0x0000_0897_05F4_136B,
    0x0000_01B7_CDFD_9D7B,
    0x0000_0057_F5FF_85E5,
    0x0000_0011_9799_812D,
    0x0000_0003_84B8_4D09,
};
// zig fmt: on

inline fn idx(i: i64) usize {
    return @intCast(i & POW10_BCE);
}

inline fn lo64(v: u128) i64 {
    return @bitCast(@as(u64, @truncate(v)));
}

inline fn hi64(v: u128) i64 {
    return @bitCast(@as(u64, @truncate(v >> 64)));
}

// Region A — 10^p (p <= 38) as one u128 at index p, split into (lo, hi) dwords.
pub inline fn pow10_128_dw0(p: i64) i64 {
    verify(p <= 38, "");
    return lo64(POW10[idx(p)]);
}
pub inline fn pow10_128_dw1(p: i64) i64 {
    verify(p <= 38, "");
    return hi64(POW10[idx(p)]);
}

// Region B — 10^(39+i) as a (lo128, hi128) pair at POW10_QUAD_BASE + (i << 1).
pub inline fn pow10_256_dw0(i: i64) i64 {
    return lo64(POW10[idx(POW10_QUAD_BASE + (i << 1))]);
}
pub inline fn pow10_256_dw1(i: i64) i64 {
    return hi64(POW10[idx(POW10_QUAD_BASE + (i << 1))]);
}
pub inline fn pow10_256_dw2(i: i64) i64 {
    return lo64(POW10[idx(POW10_QUAD_BASE + (i << 1) + 1)]);
}
pub inline fn pow10_256_dw3(i: i64) i64 {
    return hi64(POW10[idx(POW10_QUAD_BASE + (i << 1) + 1)]);
}

// POW5_64 region — 5^p (p <= 13) as a single i64 limb (5^13 < 2^31).
pub inline fn pow5_64(p: i64) i64 {
    verify(p <= 13, "");
    return POW5_64[@intCast(p & POW5_BCE)];
}

// Whole-value 10^p as a U128 — a direct Region-A element read.
pub inline fn pow10U128(p: i64) U128 {
    return U128{ .v = POW10[idx(p)] };
}

pub inline fn POW10_34() U128 {
    return pow10U128(34);
}
pub inline fn POW10_38() U128 {
    return pow10U128(38);
}

// The FNZ/canonical coefficient bound predicates over 10^34.
pub inline fn isLt_pow10_34_bool_128(dw0: i64, dw1: i64) bool {
    return cmp_int_128x128(dw0, dw1, pow10_128_dw0(34), pow10_128_dw1(34)) < 0;
}
pub inline fn isGe_pow10_34_bool_128(dw0: i64, dw1: i64) bool {
    return cmp_int_128x128(dw0, dw1, pow10_128_dw0(34), pow10_128_dw1(34)) >= 0;
}

// Core's cmp(coeff, 10^p) against the POW10 table; returns the cmp sign code.
pub inline fn cmp_int_128x128_pow10(dw0: i64, dw1: i64, p: i64) i64 {
    return cmp_int_128x128(dw0, dw1, pow10_128_dw0(p), pow10_128_dw1(p));
}

test "pow10 dword surface matches whole values" {
    // 10^19 exceeds 2^63 but fits 64 bits; verify lo/hi split.
    const p19 = pow10U128(19);
    try std.testing.expectEqual(p19.dw0(), pow10_128_dw0(19));
    try std.testing.expectEqual(p19.dw1(), pow10_128_dw1(19));
    try std.testing.expectEqual(@as(i64, 0), pow10_128_dw1(18)); // 10^18 < 2^64
    // 10^39 lo/hi via the 256 accessors.
    try std.testing.expectEqual(@as(i64, 2), pow10_256_dw2(0));
    try std.testing.expectEqual(@as(i64, 0), pow10_256_dw3(0));
}

test "pow10 multiplicative chain" {
    var i: i64 = 1;
    while (i <= 38) : (i += 1) {
        try std.testing.expectEqual(POW10[idx(i)], POW10[idx(i - 1)] * 10);
    }
}

test "pow5 table" {
    try std.testing.expectEqual(@as(i64, 1220703125), pow5_64(13));
}
