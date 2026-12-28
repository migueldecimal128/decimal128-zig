// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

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

    // Trap probe: runs one kernel call per launch, for the tests that require
    // a call to abort (a panic ends the process, so it is observed from
    // outside). Built only for the test step.
    const probe_mod = b.createModule(.{
        .root_source_file = b.path("src/trap_probe.zig"),
        .target = target,
        .optimize = optimize,
    });
    probe_mod.addOptions("build_options", build_options);
    const probe_exe = b.addExecutable(.{ .name = "trap_probe", .root_module = probe_mod });

    // Test binary over the same root, with the probe's path in its options;
    // internal files are pulled in by the `test { _ = @import(...) }`
    // reference list in decimal128.zig (D-Z10).
    const test_options = b.addOptions();
    test_options.addOption(bool, "verify", verify_enabled);
    // -Dcairo=false skips the Cairo University vectors (8.9M cases) in the
    // Rosetta tests; CI's variant runs use it (CairoVectorsWorkOrder.md).
    const cairo_enabled = b.option(bool, "cairo", "run the Cairo vectors in the Rosetta tests (default true)") orelse true;
    test_options.addOption(bool, "cairo", cairo_enabled);
    test_options.addOptionPath("trap_probe", probe_exe.getEmittedBin());
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/decimal128.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_mod.addOptions("build_options", test_options);
    const tests = b.addTest(.{ .root_module = test_mod });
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

    // Transcendental sweep (D48ZigWorkOrder.md Z-12): the engine widesweep.py
    // gen-rosetta reads to regenerate the transc Rosetta files.
    const widesweep_mod = b.createModule(.{
        .root_source_file = b.path("bench/widesweep.zig"),
        .target = target,
        .optimize = optimize,
    });
    widesweep_mod.addImport("decimal128", mod);
    // `-Dhard=true` sweeps widesweep_hard.txt (boundary-stress inputs, Phase 6b).
    const sweep_options = b.addOptions();
    sweep_options.addOption(bool, "hard", b.option(bool, "hard", "widesweep: use the boundary-stress inputs") orelse false);
    widesweep_mod.addOptions("sweep_options", sweep_options);
    const widesweep_exe = b.addExecutable(.{ .name = "widesweep", .root_module = widesweep_mod });
    const run_widesweep = b.addRunArtifact(widesweep_exe);
    const widesweep_step = b.step("widesweep", "Transcendental sweep (prints to stderr)");
    widesweep_step.dependOn(&run_widesweep.step);

    // Transcendental ns/op on the transcendental benchmark pools
    // (resources/d48/bench_pool.txt, named for the D48 work that created them;
    // D48ZigWorkOrder.md Z-12).
    // `zig build transcendental -Doptimize=ReleaseFast`.
    const trans_mod = b.createModule(.{
        .root_source_file = b.path("bench/transcendental.zig"),
        .target = target,
        .optimize = optimize,
    });
    trans_mod.addImport("decimal128", mod);
    trans_mod.link_libc = true; // clock_gettime
    const trans_exe = b.addExecutable(.{ .name = "transcendental", .root_module = trans_mod });
    const run_trans = b.addRunArtifact(trans_exe);
    const trans_step = b.step("transcendental", "Transcendental ns/op on the shared bench pools");
    trans_step.dependOn(&run_trans.step);
}
