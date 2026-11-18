//! Internal assertion contracts — CrossPlatformArchitecture.md §9.
//!
//! Three contracts, identical in behavior across every port, spelled in Zig's
//! idiom (D-Z6):
//!
//!   - `verify(cond, msg)` — compile-gated state assertion (§9.1). Emitted only
//!     under `-Dverify`; when the build option is off the check compiles to
//!     nothing. Zig's argument order is `(cond, msg)` — a deliberate divergence
//!     from Swift's message-first closure form (Zig has no trailing closure).
//!   - `demand(cond, msg)` — production runtime guard (§9.2): always evaluated,
//!     routes to `impossible` on failure; survives into release builds.
//!   - `impossible(msg)` — unconditional abort (§9.3), the Zig spelling of
//!     Swift's `-> Never` / C `noreturn` (`@panic`).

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
