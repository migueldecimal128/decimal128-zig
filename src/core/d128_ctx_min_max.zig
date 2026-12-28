// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Context-aware IEEE 754-2019 Section 5.3.1 min/max. The quiet forms (d128_minimum,
//! d128_maximum, ...) raise no flags. The _ctx forms add flag observability: they check
//! the inputs before dispatching to the quiet form and record invalidOperation on ctx
//! when either operand is a signaling NaN, then return the quiet form's result (a
//! quieted NaN per IEEE).

const d = @import("d128.zig");
const D128 = d.D128;
const Context = @import("context.zig").Context;
const mm = @import("d128_min_max.zig");

pub fn d128_minimum_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSignaling(x) or d.d128_isSignaling(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_minimum(x, y);
}
pub fn d128_maximum_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSignaling(x) or d.d128_isSignaling(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_maximum(x, y);
}
pub fn d128_minimumNumber_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSignaling(x) or d.d128_isSignaling(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_minimumNumber(x, y);
}
pub fn d128_maximumNumber_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSignaling(x) or d.d128_isSignaling(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_maximumNumber(x, y);
}
pub fn d128_minimumMagnitude_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSignaling(x) or d.d128_isSignaling(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_minimumMagnitude(x, y);
}
pub fn d128_maximumMagnitude_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSignaling(x) or d.d128_isSignaling(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_maximumMagnitude(x, y);
}
pub fn d128_minimumMagnitudeNumber_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSignaling(x) or d.d128_isSignaling(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_minimumMagnitudeNumber(x, y);
}
pub fn d128_maximumMagnitudeNumber_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSignaling(x) or d.d128_isSignaling(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_maximumMagnitudeNumber(x, y);
}
