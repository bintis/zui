// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const zui = @import("../../root.zig");
const common = @import("../../frame.zig");
const features = @import("../../features.zig");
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

pub fn capabilities(c: *const Canvas) zui.Capabilities {
    const t = c.target;
    const d = t.device;
    const imports = features.active.external_import;
    return .{
        .backend = .vulkan,
        .present = if (t.actual_mailbox) .mailbox else .fifo,
        .transparent = t.blended,
        .readback = true,
        .bc7 = d.compressed,
        .gpu_timing = t.timer != null,
        .dma_buf = imports and d.import_dmabuf,
        .dxgi_shared = imports and d.import_win32,
        .iosurface = imports and d.import_metal,
        .pipeline_cache = desktop,
        .export_dma_buf = desktop and d.exporting != null,
        .max_image_dimension = d.max_image_dim,
        .partial_copy = false,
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
    m.changed_pixels = m.redrawn_pixels;
    const slot = &t.slots[t.slot];
    m.staged_bytes = slot.fed;
    m.raster_pixels = slot.texels;
    t.session.accepted();
}
