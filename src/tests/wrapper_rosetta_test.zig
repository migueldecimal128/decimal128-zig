// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

// Rosetta parity through the PUBLIC `Decimal128` API (the wrapper variant,
// WrapperLayer.md §7). Same corpora and files as the core runner (the shared
// data, minus this port's wrapper exclusions), but every case is driven through
// public methods and compared by rendered string + flags. Green here means the
// wrapper faithfully transduces the validated core, with every file's counts
// exactly as resources/rosetta/expected.tsv says. A native file the wrapper
// can't run needs a `zig:wrapper` line in native.exclude, with its reason.

const gate = @import("../wrapper/rosetta/wrapper_gate.zig");
const build_options = @import("build_options");

test "rosettaWrapperDectest" {
    try gate.runSource("dectest");
}

test "rosettaWrapperFptest" {
    try gate.runSource("fptest");
}

test "rosettaWrapperIntel" {
    try gate.runSource("intel");
}

// The Cairo University vectors (CairoVectorsWorkOrder.md); -Dcairo=false
// skips them (CI variant runs).
test "rosettaWrapperCairo" {
    if (!build_options.cairo) return error.SkipZigTest;
    try gate.runSource("cairo");
}

// The native files run are exactly expected.tsv's native rows.
test "rosettaWrapperNativeSelection" {
    try gate.nativeSelection();
}

// Every native file, each checked against its own row.
test "rosettaWrapperNative" {
    try gate.runSource("native");
}
