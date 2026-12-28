// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Trap probe (test builds only): runs one primitive kernel call named on the
//! command line, for the tests that require a call to abort. A Zig panic ends
//! the process, so the abort is observed from outside (testing.zig
//! `expectTrap`), as Swift's `#expect(processExitsWith: .failure)` does.
//!
//!   trap_probe <kernel> <i64 args...>

const std = @import("std");
const u128_divrem = @import("primitive/u128_divrem.zig");
const u256_addsub = @import("primitive/u256_addsub.zig");
const u256_mul = @import("primitive/u256_mul.zig");
const u256_divrem64 = @import("primitive/u256_divrem64.zig");
const mul_pow10 = @import("primitive/mul_pow10.zig");

pub fn main(init: std.process.Init) !void {
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    if (argv.len < 2) return error.Usage;
    var a: [8]i64 = @splat(0);
    for (argv[2..], 0..) |s, i| a[i] = try std.fmt.parseInt(i64, s, 10);
    const k = argv[1];
    if (std.mem.eql(u8, k, "divRem_q128r64_128x64")) {
        _ = u128_divrem.divRem_q128r64_128x64(a[0], a[1], a[2]);
    } else if (std.mem.eql(u8, k, "divRem_q128r128_128x128")) {
        _ = u128_divrem.divRem_q128r128_128x128(a[0], a[1], a[2], a[3]);
    } else if (std.mem.eql(u8, k, "add_256_256x256")) {
        _ = u256_addsub.add_256_256x256(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]);
    } else if (std.mem.eql(u8, k, "add_256_256x128")) {
        _ = u256_addsub.add_256_256x128(a[0], a[1], a[2], a[3], a[4], a[5]);
    } else if (std.mem.eql(u8, k, "add_256_256x64")) {
        _ = u256_addsub.add_256_256x64(a[0], a[1], a[2], a[3], a[4]);
    } else if (std.mem.eql(u8, k, "sub_256_256x256")) {
        _ = u256_addsub.sub_256_256x256(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]);
    } else if (std.mem.eql(u8, k, "mul_256_256x64")) {
        _ = u256_mul.mul_256_256x64(a[0], a[1], a[2], a[3], a[4]);
    } else if (std.mem.eql(u8, k, "mul_256_256x128")) {
        _ = u256_mul.mul_256_256x128(a[0], a[1], a[2], a[3], a[4], a[5]);
    } else if (std.mem.eql(u8, k, "mul_256_256x256")) {
        _ = u256_mul.mul_256_256x256(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]);
    } else if (std.mem.eql(u8, k, "divRem_q256r64_256x64")) {
        _ = u256_divrem64.divRem_q256r64_256x64(a[0], a[1], a[2], a[3], a[4]);
    } else if (std.mem.eql(u8, k, "mulPow10_256_128")) {
        _ = mul_pow10.mulPow10_256_128(a[0], a[1], a[2]);
    } else if (std.mem.eql(u8, k, "mulPow10_256_256")) {
        _ = mul_pow10.mulPow10_256_256(a[0], a[1], a[2], a[3], a[4]);
    } else {
        return error.UnknownKernel;
    }
}
