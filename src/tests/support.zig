// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Shared test helpers (test builds only): the unsigned views of i64 limbs that
//! Swift's BigIntHelpers.swift gives (here native u512, wide enough for every
//! oracle), a SplitMix64 RNG, and `expectTrap`, which runs a kernel call in the
//! trap probe (src/trap_probe.zig) and requires it to abort, as Swift's
//! `#expect(processExitsWith: .failure)` does.

const std = @import("std");
const build_options = @import("build_options");

pub const BI = u512;

/// The unsigned value of a 64-bit limb.
pub fn ubig(x: i64) BI {
    return @as(u64, @bitCast(x));
}

/// The unsigned value of (dw1:dw0).
pub fn big128(dw0: i64, dw1: i64) BI {
    return (ubig(dw1) << 64) | ubig(dw0);
}

/// The unsigned value of (dw3:dw2:dw1:dw0).
pub fn big256(dw0: i64, dw1: i64, dw2: i64, dw3: i64) BI {
    return (ubig(dw3) << 192) | (ubig(dw2) << 128) | (ubig(dw1) << 64) | ubig(dw0);
}

pub fn ten(k: i64) BI {
    var r: BI = 1;
    var i: i64 = 0;
    while (i < k) : (i += 1) r *= 10;
    return r;
}

/// Limb `i` (0 = lowest) of x, as a signed dword.
pub fn limb(x: BI, i: u9) i64 {
    return @bitCast(@as(u64, @truncate(x >> (64 * i))));
}

/// Deterministic test RNG (SplitMix64), so a failure reproduces.
pub const SplitMix64 = struct {
    state: u64,

    pub fn next(self: *SplitMix64) u64 {
        self.state +%= 0x9E37_79B9_7F4A_7C15;
        var z = self.state;
        z = (z ^ (z >> 30)) *% 0xBF58_476D_1CE4_E5B9;
        z = (z ^ (z >> 27)) *% 0x94D0_49BB_1331_11EB;
        return z ^ (z >> 31);
    }

    pub fn nextU128(self: *SplitMix64) u128 {
        const lo = self.next();
        const hi = self.next();
        return (@as(u128, hi) << 64) | lo;
    }

    /// Uniform in lo..=hi (modulo bias is irrelevant for tests).
    pub fn range(self: *SplitMix64, lo: i64, hi: i64) i64 {
        return lo + @as(i64, @intCast(self.next() % @as(u64, @intCast(hi - lo + 1))));
    }

    /// In [0, n), n > 0.
    pub fn below(self: *SplitMix64, n: BI) BI {
        var x: u1024 = 0;
        var i: usize = 0;
        while (i < 9) : (i += 1) x = (x << 64) | self.next();
        return @intCast(x % n);
    }
};

/// Runs `kernel(args)` in the trap probe and requires the process to abort with
/// a Zig panic (a trap probe that fails to start is not an abort).
pub fn expectTrap(kernel: []const u8, args: []const i64) !void {
    const a = std.testing.allocator;
    var threaded: std.Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var argv: std.ArrayList([]const u8) = .empty;
    defer {
        for (argv.items[2..]) |s| a.free(s);
        argv.deinit(a);
    }
    try argv.append(a, build_options.trap_probe);
    try argv.append(a, kernel);
    for (args) |x| try argv.append(a, try std.fmt.allocPrint(a, "{d}", .{x}));
    const r = try std.process.run(a, io, .{ .argv = argv.items });
    defer a.free(r.stdout);
    defer a.free(r.stderr);
    const exited_ok = switch (r.term) {
        .exited => |code| code == 0,
        else => false,
    };
    if (exited_ok or std.mem.indexOf(u8, r.stderr, "panic") == null) {
        std.debug.print("expected a trap: {s} {any}\nstderr: {s}\n", .{ kernel, args, r.stderr });
        return error.ExpectedTrap;
    }
}

const D128 = @import("../core/d128.zig").D128;
const d128_parse = @import("../core/d128_parse.zig").d128_parse;

/// Parse a decimal literal the test knows is valid.
pub fn dec(text: []const u8) D128 {
    var x: D128 = undefined;
    if (!d128_parse(text, &x)) std.debug.panic("bad literal {s}", .{text});
    return x;
}

/// Read a test resource (path relative to the repo root).
pub fn readResource(a: std.mem.Allocator, path: []const u8) ![]u8 {
    var threaded: std.Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    return std.Io.Dir.cwd().readFileAlloc(threaded.io(), path, a, .limited(64 * 1024 * 1024));
}
