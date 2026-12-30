// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");
const common = @import("../../frame.zig");
const features = @import("../../features.zig");
const Target = @import("../../gpu/target.zig").Target;
const Canvas = @import("../../canvas.zig").Canvas;
const builtin = @import("builtin");
const desktop = builtin.os.tag == .linux and !builtin.abi.isAndroid();

pub fn status(c: *const Canvas) zui.Status {
    const t = c.target;
    const session = &t.session;
    const d = t.device;
    const state = session.state(c.size, d.lost(), t.stale and t.exports.len == 0);
    const textures = &c.atlas.textures;
    const dirty = common.needsDisplay(c);
    return session.report(state, dirty, textures.uploads.items.len > 0, t.unread, d.generation);
}

pub fn prepare(c: *Canvas) zui.Status {
    const t = c.target;
    const state = status(c);
    switch (state.state) {
        .ready, .busy, .stale => {},
        else => return state,
    }
    t.prepare() catch |err| {
        t.session.busy = err == error.Busy;
        if (err == error.SurfaceLost) t.session.detached = true;
        return status(c);
    };
    return status(c);
}

fn presentation(t: *const Target) zui.Presentation {
    if (t.session.detached or t.device.lost()) return .unavailable;
    if (t.exports.len > 0) return .dma_buf;
    if (t.stale or t.swapchain == null) return .unavailable;
    return if (t.actual_mailbox) .mailbox else .fifo;
}

pub fn capabilities(c: *const Canvas) zui.Capabilities {
    const t = c.target;
    const d = t.device;
    const imports = features.active.external_import;
    const mode = presentation(t);
    return .{
        .backend = zui.renderer,
        .present = mode,
        .transparent = mode != .unavailable and t.blended,
        .readback = true,
        .bc7 = d.compressed,
        .gpu_timing = t.timer != null and d.tick > 0,
        .dma_buf = imports and d.import_dmabuf,
        .dxgi_shared = imports and d.import_win32,
        .iosurface = imports and d.import_metal,
        .pipeline_cache = desktop,
        .export_dma_buf = desktop and d.exporting != null,
        .max_image_dimension = d.max_image_dim,
        .partial_copy = @import("../../gpu/target.zig").preserve and t.exports.len == 0,
        .dirty_present = d.present_regions,
    };
}

pub fn diagnostics(c: *const Canvas) zui.Diagnostics {
    const t = c.target;
    var result = t.session.metrics;
    result.phases = t.laps.ns;
    return result;
}

pub fn record(c: *Canvas, shown: zui.Frame) void {
    const t = c.target;
    const m = &t.session.metrics;
    m.uploaded_bytes = @intCast(c.atlas.textures.uploaded);
    if (!shown.drawn) return;
    m.redrawn_pixels = common.pixels(shown.rects, t.width, t.height);
    if (t.exports.len > 0) m.changed_pixels = m.redrawn_pixels;
    t.session.accepted();
}

test "only a configured chain or an export slot reports a presentation mode" {
    const t = std.testing;
    var d: @import("../../gpu/device.zig").Device = undefined;
    var target = Target{ .device = &d, .width = 8, .height = 8 };
    target.mailbox = true;
    try t.expectEqual(zui.Presentation.unavailable, presentation(&target));
    target.swapchain = @ptrFromInt(8);
    target.stale = false;
    try t.expectEqual(zui.Presentation.fifo, presentation(&target));
    target.actual_mailbox = true;
    try t.expectEqual(zui.Presentation.mailbox, presentation(&target));
    target.stale = true;
    try t.expectEqual(zui.Presentation.unavailable, presentation(&target));
    target.swapchain = null;
    var out: [1]@import("../../gpu/export.zig").Buffer = undefined;
    target.exports = &out;
    try t.expectEqual(zui.Presentation.dma_buf, presentation(&target));
    target.session.detached = true;
    try t.expectEqual(zui.Presentation.unavailable, presentation(&target));
}
