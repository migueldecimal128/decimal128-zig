// Rosetta parity through the PUBLIC `Decimal128` API (the wrapper variant,
// WrapperLayer.md §7). Same corpora and files as the core runner (the shared
// data, minus this port's wrapper exclusions), but every case is driven through
// public methods and compared by rendered string + flags. Green here means the
// wrapper faithfully transduces the validated core, with every file's counts
// exactly as resources/rosetta/expected.tsv says. A native file the wrapper
// can't run needs a `zig:wrapper` line in native.exclude, with its reason.

const gate = @import("../wrapper/rosetta/wrapper_gate.zig");
const shared = @import("../core/rosetta/shared.zig");

test "rosettaWrapperDectest" {
    try gate.runSource("dectest");
}

test "rosettaWrapperFptest" {
    try gate.runSource("fptest");
}

test "rosettaWrapperIntel" {
    try gate.runSource("intel");
}

// The Cairo vectors (8.9M cases): opt-in, ROSETTA_CAIRO=1
// (CairoVectorsWorkOrder.md D-3). Without it the test reports skipped.
test "rosettaWrapperCairo" {
    if (!shared.cairoEnabled()) return error.SkipZigTest;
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
