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
}
