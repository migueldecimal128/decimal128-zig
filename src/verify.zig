// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! The three internal assertion contracts (CrossPlatformArchitecture.md Section 9),
//! identical in behavior across every port and spelled in each language's idiom:
//!   - verify -- compile-gated state assertion (Section 9.1): checked only in a verify
//!     build, compiled to nothing otherwise.
//!   - demand -- production runtime guard (Section 9.2): always evaluated; routes
//!     through impossible on failure.
//!   - impossible -- unconditional abort for unreachable code (Section 9.3); it does
//!     not return.
//! The empty string "" is the legal way to omit a message (the regime prohibits
//! defaulting it).
//!
//! In Zig: verify(cond, msg) is emitted only under -Dverify (D-Z6). Zig's argument order
//! is (cond, msg) -- a deliberate divergence from Swift's message-first closure form
//! (Zig has no trailing closure). impossible(msg) is @panic, the Zig spelling of
//! Swift's -> Never / C noreturn.

const build_options = @import("build_options");

/// Compile-gated state assertion (CrossPlatformArchitecture.md Section 9.1):
/// the condition is evaluated and checked only in a verify build; otherwise
/// this is a no-op and the condition is never evaluated. An empty msg renders
/// as "verify failed".
pub inline fn verify(cond: bool, msg: []const u8) void {
    if (build_options.verify) {
        if (!cond) {
            impossible(if (msg.len == 0) "verify failed" else msg);
        }
    }
}

/// Production runtime guard (CrossPlatformArchitecture.md Section 9.2): always
/// evaluated; aborts through impossible when cond is false. Message first,
/// condition second. An empty msg renders as "demand failed".
pub inline fn demand(cond: bool, msg: []const u8) void {
    if (!cond) {
        impossible(if (msg.len == 0) "demand failed" else msg);
    }
}

/// Unconditional abort marking unreachable code (CrossPlatformArchitecture.md
/// Section 9.3); never returns.
pub fn impossible(msg: []const u8) noreturn {
    @panic(msg);
}
