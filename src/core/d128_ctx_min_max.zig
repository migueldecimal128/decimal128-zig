//! The _ctx forms of minimum/maximum: invalidOperation is recorded on ctx when
//! either operand is a signaling NaN; the result is the quiet form's.

const d = @import("d128.zig");
const D128 = d.D128;
const Context = @import("context.zig").Context;
const mm = @import("d128_min_max.zig");

pub fn d128_minimum_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSNAN(x) or d.d128_isSNAN(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_minimum(x, y);
}
pub fn d128_maximum_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSNAN(x) or d.d128_isSNAN(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_maximum(x, y);
}
pub fn d128_minimumNumber_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSNAN(x) or d.d128_isSNAN(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_minimumNumber(x, y);
}
pub fn d128_maximumNumber_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSNAN(x) or d.d128_isSNAN(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_maximumNumber(x, y);
}
pub fn d128_minimumMagnitude_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSNAN(x) or d.d128_isSNAN(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_minimumMagnitude(x, y);
}
pub fn d128_maximumMagnitude_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSNAN(x) or d.d128_isSNAN(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_maximumMagnitude(x, y);
}
pub fn d128_minimumMagnitudeNumber_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSNAN(x) or d.d128_isSNAN(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_minimumMagnitudeNumber(x, y);
}
pub fn d128_maximumMagnitudeNumber_ctx(x: D128, y: D128, ctx: *Context) D128 {
    if (d.d128_isSNAN(x) or d.d128_isSNAN(y)) {
        ctx.flags.set(.INVALID_OPERATION);
    }
    return mm.d128_maximumMagnitudeNumber(x, y);
}
