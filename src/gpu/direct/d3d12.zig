// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const builtin = @import("builtin");

const own = if (builtin.os.tag == .windows) @import("d3d12_gpu.zig") else struct {
    pub const Host = struct {};
    pub const Buffer = struct {};
    pub const Image = struct {};
    pub const View = struct {};
    pub const Sampler = struct {};
    pub const Set = struct {};
    pub const PipelineLayout = struct {};
    pub const Pipeline = struct {};
    pub const Stamps = struct {};
    pub const Chain = struct {};
    pub const Gpu = struct {};
};

pub const Host = own.Host;
pub const Buffer = own.Buffer;
pub const Image = own.Image;
pub const View = own.View;
pub const Sampler = own.Sampler;
pub const Set = own.Set;
pub const PipelineLayout = own.PipelineLayout;
pub const Pipeline = own.Pipeline;
pub const Stamps = own.Stamps;
pub const Chain = own.Chain;
pub const Gpu = own.Gpu;
