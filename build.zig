const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // `-Dverify` arms the compile-gated verify() assertions (D-Z6). Off by
    // default; the gate suite runs one armed pass.
    const verify_enabled = b.option(bool, "verify", "Arm verify() assertions") orelse false;
    const build_options = b.addOptions();
    build_options.addOption(bool, "verify", verify_enabled);
    // `-Dwide=d48` routes exp/exp10/ln/log10/pow/pown through the 48-digit D48
    // domain instead of D38 (D48ZigPrototypeWorkOrder.md D-1). Default d38.
    const Wide = enum { d38, d48 };
    const wide = b.option(Wide, "wide", "Internal extended-precision domain for the transcendentals (d38|d48)") orelse .d38;
    build_options.addOption(bool, "wide_d48", wide == .d48);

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

    // D38-vs-D48 differential sweep (D48ZigPrototypeWorkOrder.md Phase 3): run
    // once per `-Dwide` value and diff with workorder/d48-prototype/widesweep.py.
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
    const widesweep_step = b.step("widesweep", "D38-vs-D48 differential sweep (prints to stderr)");
    widesweep_step.dependOn(&run_widesweep.step);

    // Transcendental ns/op, D38 vs D48 (D48ZigPrototypeWorkOrder.md Phase 6).
    // `zig build transcendental -Doptimize=ReleaseFast -Dwide=d38|d48`.
    const trans_mod = b.createModule(.{
        .root_source_file = b.path("bench/transcendental.zig"),
        .target = target,
        .optimize = optimize,
    });
    trans_mod.addImport("decimal128", mod);
    trans_mod.link_libc = true; // clock_gettime
    const trans_exe = b.addExecutable(.{ .name = "transcendental", .root_module = trans_mod });
    const run_trans = b.addRunArtifact(trans_exe);
    const trans_step = b.step("transcendental", "Transcendental ns/op (D38 vs D48 via -Dwide)");
    trans_step.dependOn(&run_trans.step);

    // D48 kernel vs native operator, isolated (Phase 6). Rooted in src/ to reach
    // the primitives. `zig build d48kernels -Doptimize=ReleaseFast`.
    const kern_mod = b.createModule(.{
        .root_source_file = b.path("src/d48_kernel_bench.zig"),
        .target = target,
        .optimize = optimize,
    });
    kern_mod.addOptions("build_options", build_options);
    kern_mod.link_libc = true; // clock_gettime
    const kern_exe = b.addExecutable(.{ .name = "d48kernels", .root_module = kern_mod });
    const run_kern = b.addRunArtifact(kern_exe);
    const kern_step = b.step("d48kernels", "D48 Phase 6 kernels vs native u320 operators");
    kern_step.dependOn(&run_kern.step);
}
