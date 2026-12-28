// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Rosetta — the core runner (RosettaHarnessAlignmentWorkOrder.md). One test per
// source; each runs every file the shared data selects (files.index, or
// native.index minus native.exclude), prints the ROSETTA report lines, and
// checks every file's counts against resources/rosetta/expected.tsv. Green = no
// failures and every count exactly as expected.

const dispatch = @import("../core/rosetta/dispatch.zig");
const build_options = @import("build_options");

test "rosettaCoreDectest" {
    try dispatch.runSource("dectest");
}

test "rosettaCoreFptest" {
    try dispatch.runSource("fptest");
}

test "rosettaCoreIntel" {
    try dispatch.runSource("intel");
}

// The Cairo University vectors (CairoVectorsWorkOrder.md); -Dcairo=false
// skips them (CI variant runs).
test "rosettaCoreCairo" {
    if (!build_options.cairo) return error.SkipZigTest;
    try dispatch.runSource("cairo");
}

// The native files run are exactly expected.tsv's native rows.
test "rosettaCoreNativeSelection" {
    try dispatch.nativeSelection();
}

// Every native file (Zig has no parameterized tests, so one test runs them all,
// each checked against its own row).
test "rosettaCoreNative" {
    try dispatch.runSource("native");
}
