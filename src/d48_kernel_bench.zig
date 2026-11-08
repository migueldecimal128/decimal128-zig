//! D48 kernel-isolated microbenchmark (D48ZigPrototypeWorkOrder.md Phase 6):
//! each Phase 6 kernel vs the native u320 operator it replaced, on a pool of 64
//! representative D48 operands; plus the Phase 6b W96 slow-path ops (native u640
//! division). Lives under src/ because it calls internal primitives.
//! `zig build d48kernels -Doptimize=ReleaseFast`.

const std = @import("std");
const n320 = @import("primitive/u320_native.zig");
const recip = @import("primitive/div_pow10_recipmul320.zig");
const div320 = @import("primitive/u320_div_mg.zig");
const isqrt = @import("primitive/u320_isqrt.zig");
const w96 = @import("core/w96.zig");

const POOL = 64;
const reps = 7;

fn nowNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

const Kind = enum { divpow10_native, divpow10_recipmul, div_native, div_mg, sqrt_native, sqrt_newton, w96_mul, w96_div, w96_sqrt };

const Operand = struct { x: u320, y: u160, k: i64 };

inline fn run(comptime kind: Kind, o: Operand) u320 {
    return switch (kind) {
        .divpow10_native => n320.divPow10_q320res_native(o.x, o.k).quot,
        .divpow10_recipmul => recip.divPow10_q320res_320_recipmul(o.x, o.k).quot,
        .div_native => (o.x / o.y) ^ (o.x % o.y),
        .div_mg => blk: {
            const r = div320.divRem_320_160_mg(o.x, o.y);
            break :blk r.quot ^ r.rem;
        },
        .sqrt_native => std.math.sqrt(o.x),
        .sqrt_newton => isqrt.isqrt_320(o.x),
        // W96 slow-path ops (Phase 6b) on 95–96-digit operands built from x.
        .w96_mul => w96.mul(.{ .sign = false, .qExp = -95, .coeff = o.x }, .{ .sign = false, .qExp = -95, .coeff = o.x ^ 1 }).coeff,
        .w96_div => w96.div(.{ .sign = false, .qExp = -95, .coeff = o.x }, .{ .sign = false, .qExp = -95, .coeff = o.x ^ 1 }).coeff,
        .w96_sqrt => w96.sqrt(.{ .sign = false, .qExp = -95, .coeff = o.x }).coeff,
    };
}

fn pass(comptime kind: Kind, pool: *[POOL]Operand, passes: u64) u64 {
    var sink: u320 = 0;
    const t0 = nowNs();
    var p: u64 = 0;
    while (p < passes) : (p += 1) {
        for (pool) |*o| {
            std.mem.doNotOptimizeAway(o);
            sink ^= run(kind, o.*);
        }
    }
    std.mem.doNotOptimizeAway(&sink);
    return nowNs() - t0;
}

fn ns(comptime kind: Kind, pool: *[POOL]Operand) f64 {
    var passes: u64 = 1;
    while (pass(kind, pool, passes) < 2_000_000) passes *= 2;
    const per = @as(f64, @floatFromInt(pass(kind, pool, passes))) / @as(f64, @floatFromInt(passes));
    const target: u64 = @max(1, @as(u64, @intFromFloat(30_000_000.0 / per)));
    var best: f64 = std.math.floatMax(f64);
    for (0..reps) |_| {
        const v = @as(f64, @floatFromInt(pass(kind, pool, target))) / @as(f64, @floatFromInt(target * POOL));
        best = @min(best, v);
    }
    return best;
}

pub fn main() void {
    var prng = std.Random.DefaultPrng.init(48);
    const rand = prng.random();
    const p48 = n320.pow10_320(48);
    const p47 = n320.pow10_320(47);
    var pool: [POOL]Operand = undefined;
    for (&pool) |*o| {
        // A 95–96-digit product / scaled numerator / radicand, a 48-digit divisor,
        // and a finalize-sized k (drop 47–48 digits).
        const a = p47 + rand.uintLessThan(u320, p48 - p47);
        const b = p47 + rand.uintLessThan(u320, p48 - p47);
        o.* = .{ .x = a * b, .y = @intCast(b), .k = 47 + @as(i64, rand.uintLessThan(u8, 2)) };
    }
    std.debug.print("kernel              ns/op\n", .{});
    inline for (@typeInfo(Kind).@"enum".fields) |f| {
        std.debug.print("{s:18} {d:7.1}\n", .{ f.name, ns(@enumFromInt(f.value), &pool) });
    }
}
