const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // `-Dverify` arms the compile-gated verify() assertions (D-Z6). Off by
    // default; the gate suite runs one armed pass.
    const verify_enabled = b.option(bool, "verify", "Arm verify() assertions") orelse false;
    const build_options = b.addOptions();
    build_options.addOption(bool, "verify", verify_enabled);

    // The public library module: root re-exports only the wrapper (D-Z1).
    const mod = b.addModule("decimal128", .{
        .root_source_file = b.path("src/decimal128.zig"),
        .target = target,
        .optimize = optimize,
    });
    mod.addOptions("build_options", build_options);

    // Test binary over the same root; internal files are pulled in by the
    // `test { _ = @import(...) }` reference list in decimal128.zig (D-Z10).
    const tests = b.addTest(.{ .root_module = mod });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run all in-file tests + Rosetta");
    test_step.dependOn(&run_tests.step);

    // Comparison microbenchmark (BenchmarkMatrix.md taxonomy — SQ/NQ/OQ/FQ +
    // mul/div). Fixed-input cross-port baseline vs the C reference; no
    // same-language peer. Build ReleaseFast: `zig build bench -Doptimize=ReleaseFast`.
    const bench_mod = b.createModule(.{
        .root_source_file = b.path("bench/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    bench_mod.addImport("decimal128", mod);
    bench_mod.link_libc = true; // clock_gettime
    const bench_exe = b.addExecutable(.{ .name = "bench", .root_module = bench_mod });
    const run_bench = b.addRunArtifact(bench_exe);
    const bench_step = b.step("bench", "Run the comparison microbenchmark");
    bench_step.dependOn(&run_bench.step);

    // Swept microbenchmark (4096-input average per band over the shared
    // decimal128-resources/swept corpus). `zig build swept -Doptimize=ReleaseFast`.
    const swept_mod = b.createModule(.{
        .root_source_file = b.path("bench/swept.zig"),
        .target = target,
        .optimize = optimize,
    });
    swept_mod.addImport("decimal128", mod);
    swept_mod.link_libc = true; // clock_gettime
    const swept_exe = b.addExecutable(.{ .name = "swept", .root_module = swept_mod });
    const run_swept = b.addRunArtifact(swept_exe);
    const swept_step = b.step("swept", "Run the swept microbenchmark");
    swept_step.dependOn(&run_swept.step);
}
