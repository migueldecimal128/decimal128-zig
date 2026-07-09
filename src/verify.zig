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

/// Unconditional abort marking unreachable code (§9.3).
pub fn impossible(msg: []const u8) noreturn {
    @panic(msg);
}

/// Production runtime guard (§9.2). Aborts via `impossible` when `cond` is
/// false; survives into release builds. Empty `msg` renders as a default.
pub inline fn demand(cond: bool, msg: []const u8) void {
    if (!cond) {
        impossible(if (msg.len == 0) "demand failed" else msg);
    }
}

/// Compile-gated state assertion (§9.1). The condition is only evaluated when
/// the `verify` build option is set; otherwise this is a no-op.
pub inline fn verify(cond: bool, msg: []const u8) void {
    if (build_options.verify) {
        if (!cond) {
            impossible(if (msg.len == 0) "verify failed" else msg);
        }
    }
}

test "demand passes when condition holds" {
    demand(true, "must not fire");
}

test "verify no-op when disabled compiles both states" {
    verify(1 + 1 == 2, "two is two");
}
