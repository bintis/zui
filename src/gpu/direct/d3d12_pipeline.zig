// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const vk = @import("vulkan");
const port = @import("port.zig");
const formats = @import("formats.zig");
const programs = @import("programs.zig");
const com = @import("d3d12_com.zig");
const plans = @import("d3d12_plan.zig");
const state = @import("d3d12_state.zig");
const Gpu = @import("d3d12_gpu.zig").Gpu;

const d = com.d;
const Plan = plans.Plan;
const log = std.log.scoped(.direct);
const params_most = 32;
const views = [_]u2{ 3, 1, 2 };

pub const Param = struct {
    kind: port.Binding.Class,
    set: u8,
    held: u32 = 0,
    order: ?u8 = null,
};

pub const Read = struct { set: u8, first: u32, count: u32, want: u32 };

pub const Root = struct {
    plan: Plan,
    signature: *d.ID3D12RootSignature = undefined,
    params: [params_most]Param = undefined,
    first: u32 = 0,
    count: u32 = 0,
    reads: [plans.entries_most]Read = undefined,
    read_count: usize = 0,
    base: ?u32 = null,
    push: [2]u32 = undefined,
    push_count: u32 = 0,

    fn note(root: *Root, read: Read) void {
        for (root.reads[0..root.read_count]) |known| if (std.meta.eql(known, read)) return;
        root.reads[root.read_count] = read;
        root.read_count += 1;
    }
};

const Draft = struct {
    params: [params_most]d.D3D12_ROOT_PARAMETER = undefined,
    count: u32 = 0,
    ranges: [plans.entries_most]d.D3D12_DESCRIPTOR_RANGE = undefined,
    range_count: usize = 0,

    fn add(draft: *Draft, param: d.D3D12_ROOT_PARAMETER) port.Failure!u32 {
        if (draft.count == params_most) return error.Unsupported;
        defer draft.count += 1;
        draft.params[draft.count] = param;
        return draft.count;
    }

    fn addWords(draft: *Draft, register: u8, words: u32, sees: u2) port.Failure!u32 {
        return draft.add(.{
            .ParameterType = d.D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS,
            .unnamed_0 = .{ .Constants = .{ .ShaderRegister = register, .Num32BitValues = words } },
            .ShaderVisibility = visibility(sees),
        });
    }

    fn addTable(draft: *Draft, plan: *const Plan, wanted: Param, sees: u2) port.Failure!bool {
        const first = draft.range_count;
        for (plan.list()) |*entry| {
            const fits = entry.set == wanted.set and entry.sees == sees;
            if (!fits or entry.class != wanted.kind) continue;
            draft.ranges[draft.range_count] = .{
                .RangeType = if (entry.class == .texture)
                    d.D3D12_DESCRIPTOR_RANGE_TYPE_SRV
                else
                    d.D3D12_DESCRIPTOR_RANGE_TYPE_SAMPLER,
                .NumDescriptors = entry.count,
                .BaseShaderRegister = entry.register,
                .OffsetInDescriptorsFromTableStart = entry.held,
            };
            draft.range_count += 1;
        }
        if (draft.range_count == first) return false;
        _ = try draft.add(.{
            .ParameterType = d.D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE,
            .unnamed_0 = .{ .DescriptorTable = .{
                .NumDescriptorRanges = @intCast(draft.range_count - first),
                .pDescriptorRanges = &draft.ranges[first],
            } },
            .ShaderVisibility = visibility(sees),
        });
        return true;
    }

    fn addBuffer(draft: *Draft, entry: *const plans.Entry) port.Failure!void {
        _ = try draft.add(.{
            .ParameterType = if (entry.class == .constants)
                d.D3D12_ROOT_PARAMETER_TYPE_CBV
            else
                d.D3D12_ROOT_PARAMETER_TYPE_SRV,
            .unnamed_0 = .{ .Descriptor = .{ .ShaderRegister = entry.register } },
            .ShaderVisibility = visibility(entry.sees),
        });
    }
};

fn visibility(sees: u2) d.D3D12_SHADER_VISIBILITY {
    return switch (sees) {
        1 => d.D3D12_SHADER_VISIBILITY_VERTEX,
        2 => d.D3D12_SHADER_VISIBILITY_PIXEL,
        else => d.D3D12_SHADER_VISIBILITY_ALL,
    };
}

pub fn rootOf(g: *Gpu, plan: *const Plan) port.Failure!*const Root {
    for (g.roots.items) |known| if (known.plan.eql(plan)) return known;
    try g.roots.ensureUnusedCapacity(g.gpa, 1);
    const root = try g.gpa.create(Root);
    errdefer g.gpa.destroy(root);
    root.* = .{ .plan = plan.* };
    var draft: Draft = .{};
    if (plan.base) |register| root.base = try draft.addWords(register, 2, 1);
    root.first = draft.count;
    for (0..port.sets_most) |set| for ([_]port.Binding.Class{ .texture, .sampler }) |kind| {
        const param: Param = .{ .kind = kind, .set = @intCast(set) };
        for (views) |sees| if (try draft.addTable(plan, param, sees)) {
            root.params[root.count] = param;
            root.count += 1;
        };
    };
    for (plan.list()) |*entry| {
        if (entry.class == .sampler) continue;
        const constant = entry.class == .constants;
        root.note(.{
            .set = entry.set,
            .first = entry.held,
            .count = entry.count,
            .want = if (constant) state.constants else state.shader,
        });
        if (entry.class == .texture) continue;
        try draft.addBuffer(entry);
        root.params[root.count] = .{
            .kind = entry.class,
            .set = entry.set,
            .held = entry.held,
            .order = entry.order,
        };
        root.count += 1;
    }
    if (plan.push_words > 0) try addPush(root, &draft, plan);
    root.signature = try sign(g, &draft);
    g.roots.appendAssumeCapacity(root);
    return root;
}

fn addPush(root: *Root, draft: *Draft, plan: *const Plan) port.Failure!void {
    const vertex, const fragment = plan.push;
    if (std.meta.eql(vertex, fragment)) {
        const register = vertex orelse return;
        root.push[0] = try draft.addWords(register, plan.push_words, 3);
        root.push_count = 1;
        return;
    }
    for ([_]?u8{ vertex, fragment }, [_]u2{ 1, 2 }) |given, sees| {
        const register = given orelse continue;
        root.push[root.push_count] = try draft.addWords(register, plan.push_words, sees);
        root.push_count += 1;
    }
}

fn sign(g: *Gpu, draft: *const Draft) port.Failure!*d.ID3D12RootSignature {
    const desc: d.D3D12_ROOT_SIGNATURE_DESC = .{
        .NumParameters = draft.count,
        .pParameters = &draft.params,
        .Flags = d.D3D12_ROOT_SIGNATURE_FLAG_ALLOW_INPUT_ASSEMBLER_INPUT_LAYOUT,
    };
    var blob: [*c]d.ID3DBlob = null;
    var complaint: [*c]d.ID3DBlob = null;
    const version = d.D3D_ROOT_SIGNATURE_VERSION_1;
    const written = g.serialize(&desc, version, &blob, &complaint);
    defer dropBlob(blob);
    defer dropBlob(complaint);
    if (complaint != null) {
        const text: [*]const u8 = @ptrCast(complaint.*.lpVtbl.*.GetBufferPointer.?(complaint).?);
        const length = complaint.*.lpVtbl.*.GetBufferSize.?(complaint);
        log.err("root signature: {s}", .{std.mem.trimEnd(u8, text[0..length], "\r\n\x00")});
    }
    try com.check("D3D12SerializeRootSignature", written);
    const device = g.device;
    const calls = blob.*.lpVtbl;
    var found: ?*anyopaque = null;
    const result = device.lpVtbl.*.CreateRootSignature.?(
        device,
        0,
        calls.*.GetBufferPointer.?(blob),
        calls.*.GetBufferSize.?(blob),
        com.idOf(d.ID3D12RootSignature),
        &found,
    );
    return com.got(d.ID3D12RootSignature, "CreateRootSignature", result, found);
}

fn dropBlob(blob: [*c]d.ID3DBlob) void {
    if (blob != null) _ = blob.*.lpVtbl.*.Release.?(blob);
}

fn codeOf(program: *const port.Program, variant: u32) d.D3D12_SHADER_BYTECODE {
    const code = program.variants[if (program.variants.len > 1) variant else 0];
    return .{ .pShaderBytecode = code.ptr, .BytecodeLength = code.len };
}

fn factorOf(factor: vk.VkBlendFactor, alpha: bool) port.Failure!d.D3D12_BLEND {
    return switch (factor) {
        vk.VK_BLEND_FACTOR_ZERO => d.D3D12_BLEND_ZERO,
        vk.VK_BLEND_FACTOR_ONE => d.D3D12_BLEND_ONE,
        vk.VK_BLEND_FACTOR_SRC_COLOR => if (alpha)
            d.D3D12_BLEND_SRC_ALPHA
        else
            d.D3D12_BLEND_SRC_COLOR,
        vk.VK_BLEND_FACTOR_ONE_MINUS_SRC_COLOR => if (alpha)
            d.D3D12_BLEND_INV_SRC_ALPHA
        else
            d.D3D12_BLEND_INV_SRC_COLOR,
        vk.VK_BLEND_FACTOR_DST_COLOR => if (alpha)
            d.D3D12_BLEND_DEST_ALPHA
        else
            d.D3D12_BLEND_DEST_COLOR,
        vk.VK_BLEND_FACTOR_ONE_MINUS_DST_COLOR => if (alpha)
            d.D3D12_BLEND_INV_DEST_ALPHA
        else
            d.D3D12_BLEND_INV_DEST_COLOR,
        vk.VK_BLEND_FACTOR_SRC_ALPHA => d.D3D12_BLEND_SRC_ALPHA,
        vk.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA => d.D3D12_BLEND_INV_SRC_ALPHA,
        vk.VK_BLEND_FACTOR_DST_ALPHA => d.D3D12_BLEND_DEST_ALPHA,
        vk.VK_BLEND_FACTOR_ONE_MINUS_DST_ALPHA => d.D3D12_BLEND_INV_DEST_ALPHA,
        vk.VK_BLEND_FACTOR_SRC_ALPHA_SATURATE => if (alpha)
            d.D3D12_BLEND_ONE
        else
            d.D3D12_BLEND_SRC_ALPHA_SAT,
        else => {
            com.once("a blend factor is unknown");
            return error.Unsupported;
        },
    };
}

fn blendOf(
    given: *const vk.VkPipelineColorBlendAttachmentState,
) port.Failure!d.D3D12_RENDER_TARGET_BLEND_DESC {
    return .{
        .BlendEnable = @intFromBool(given.blendEnable != 0),
        .SrcBlend = try factorOf(given.srcColorBlendFactor, false),
        .DestBlend = try factorOf(given.dstColorBlendFactor, false),
        .BlendOp = given.colorBlendOp + 1,
        .SrcBlendAlpha = try factorOf(given.srcAlphaBlendFactor, true),
        .DestBlendAlpha = try factorOf(given.dstAlphaBlendFactor, true),
        .BlendOpAlpha = given.alphaBlendOp + 1,
        .LogicOp = d.D3D12_LOGIC_OP_NOOP,
        .RenderTargetWriteMask = @intCast(given.colorWriteMask & 0xf),
    };
}

pub const Made = struct {
    state: ?*d.ID3D12PipelineState = null,
    root: ?*const Root = null,
    topology: u32 = 0,
    stride: u32 = 0,
};

pub fn make(g: *Gpu, pipeline: *port.Pipeline, recipe: *const port.Recipe) port.Failure!void {
    const vertex = pipeline.vertex;
    const fragment = pipeline.fragment;
    const plan: Plan = try .of(pipeline.layout, vertex, fragment);
    const root = try rootOf(g, &plan);
    const raster = recipe.raster;
    const strip = recipe.topology == vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP;
    if (!strip and recipe.topology != vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST) {
        com.once("only triangle lists and strips are drawn");
        return error.Unsupported;
    }
    if (raster.cullMode > vk.VK_CULL_MODE_BACK_BIT) {
        com.once("both faces are culled");
        return error.Unsupported;
    }
    const biased = raster.depthBiasEnable != 0;
    var elements: [port.bindings_most]d.D3D12_INPUT_ELEMENT_DESC = undefined;
    if (recipe.attributes.len > elements.len) return error.Unsupported;
    for (elements[0..recipe.attributes.len], recipe.attributes) |*element, *given| {
        const form = formats.of(given.format) orelse return error.Unsupported;
        element.* = .{
            .SemanticName = "TEXCOORD",
            .SemanticIndex = given.location,
            .Format = form.view,
            .AlignedByteOffset = given.offset,
            .InputSlotClass = d.D3D12_INPUT_CLASSIFICATION_PER_VERTEX_DATA,
        };
    }
    var desc: d.D3D12_GRAPHICS_PIPELINE_STATE_DESC = .{
        .pRootSignature = root.signature,
        .VS = codeOf(vertex, recipe.variant),
        .PS = if (fragment) |program| codeOf(program, recipe.variant) else .{},
        .SampleMask = std.math.maxInt(u32),
        .RasterizerState = .{
            .FillMode = d.D3D12_FILL_MODE_SOLID,
            .CullMode = switch (raster.cullMode) {
                vk.VK_CULL_MODE_FRONT_BIT => d.D3D12_CULL_MODE_FRONT,
                vk.VK_CULL_MODE_BACK_BIT => d.D3D12_CULL_MODE_BACK,
                else => d.D3D12_CULL_MODE_NONE,
            },
            .FrontCounterClockwise = @intFromBool(
                raster.frontFace == vk.VK_FRONT_FACE_COUNTER_CLOCKWISE,
            ),
            .DepthBias = if (biased) @intFromFloat(raster.depthBiasConstantFactor) else 0,
            .DepthBiasClamp = if (biased) raster.depthBiasClamp else 0,
            .SlopeScaledDepthBias = if (biased) raster.depthBiasSlopeFactor else 0,
            .DepthClipEnable = @intFromBool(raster.depthClampEnable == 0),
            .MultisampleEnable = @intFromBool(recipe.samples > 1),
        },
        .InputLayout = .{
            .pInputElementDescs = &elements,
            .NumElements = @intCast(recipe.attributes.len),
        },
        .PrimitiveTopologyType = d.D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE,
        .NumRenderTargets = @intCast(recipe.colors.len),
        .SampleDesc = .{ .Count = @max(1, recipe.samples) },
    };
    desc.BlendState.IndependentBlendEnable = @intFromBool(recipe.colors.len > 1);
    for (recipe.colors, 0..) |format, at| {
        const form = formats.of(format) orelse return error.Unsupported;
        desc.RTVFormats[at] = form.view;
        const target = &desc.BlendState.RenderTarget[at];
        target.* = if (at < recipe.blends.len) try blendOf(&recipe.blends[at]) else .{
            .SrcBlend = d.D3D12_BLEND_ONE,
            .DestBlend = d.D3D12_BLEND_ZERO,
            .BlendOp = d.D3D12_BLEND_OP_ADD,
            .SrcBlendAlpha = d.D3D12_BLEND_ONE,
            .DestBlendAlpha = d.D3D12_BLEND_ZERO,
            .BlendOpAlpha = d.D3D12_BLEND_OP_ADD,
            .LogicOp = d.D3D12_LOGIC_OP_NOOP,
            .RenderTargetWriteMask = 0xf,
        };
    }
    if (formats.of(recipe.depth_format)) |form| desc.DSVFormat = form.depth;
    if (recipe.depth) |given| if (given.depthTestEnable != 0 and desc.DSVFormat != 0) {
        const keep: d.D3D12_DEPTH_STENCILOP_DESC = .{
            .StencilFailOp = d.D3D12_STENCIL_OP_KEEP,
            .StencilDepthFailOp = d.D3D12_STENCIL_OP_KEEP,
            .StencilPassOp = d.D3D12_STENCIL_OP_KEEP,
            .StencilFunc = d.D3D12_COMPARISON_FUNC_ALWAYS,
        };
        desc.DepthStencilState = .{
            .DepthEnable = 1,
            .DepthWriteMask = if (given.depthWriteEnable != 0)
                d.D3D12_DEPTH_WRITE_MASK_ALL
            else
                d.D3D12_DEPTH_WRITE_MASK_ZERO,
            .DepthFunc = given.depthCompareOp + 1,
            .FrontFace = keep,
            .BackFace = keep,
        };
    };
    var found: ?*anyopaque = null;
    const id = com.idOf(d.ID3D12PipelineState);
    const result = g.device.lpVtbl.*.CreateGraphicsPipelineState.?(g.device, &desc, id, &found);
    const what = "CreateGraphicsPipelineState";
    const made = com.got(d.ID3D12PipelineState, what, result, found) catch |failure| {
        log.err("no pipeline of {s} and {s}", .{ vertex.name, if (fragment) |f| f.name else "-" });
        g.tell();
        return failure;
    };
    pipeline.twelve = .{
        .state = made,
        .root = root,
        .topology = if (strip)
            d.D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP
        else
            d.D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST,
        .stride = recipe.stride,
    };
}

pub const Tool = struct { depth: bool, format: vk.VkFormat, pipeline: port.Pipeline };

pub const Tools = struct {
    set: port.SetLayout = .{ .held = 1 },
    layout: port.PipelineLayout = .{ .push_bytes = 24 },
    made: std.ArrayList(*Tool) = .empty,

    pub fn close(t: *Tools, g: *Gpu) void {
        for (t.made.items) |tool| {
            com.drop(tool.pipeline.twelve.state);
            g.gpa.destroy(tool);
        }
        t.made.deinit(g.gpa);
    }

    pub fn take(t: *Tools, g: *Gpu, depth: bool, format: vk.VkFormat) port.Failure!*port.Pipeline {
        for (t.made.items) |tool| {
            if (tool.depth == depth and tool.format == format) return &tool.pipeline;
        }
        t.set.slots[0] = .{
            .kind = vk.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            .first = 0,
            .count = 1,
        };
        t.layout.sets[0] = &t.set;
        const vertex = programs.named(if (depth) "resolve_depth.vert" else "blit.vert");
        const fragment = programs.named(if (depth) "resolve_depth.frag" else "blit.frag");
        if (vertex == null or fragment == null) {
            com.once("the programs of the back end are not in the pack");
            return error.Unsupported;
        }
        try t.made.ensureUnusedCapacity(g.gpa, 1);
        const tool = try g.gpa.create(Tool);
        errdefer g.gpa.destroy(tool);
        tool.* = .{
            .depth = depth,
            .format = format,
            .pipeline = .{ .layout = &t.layout, .vertex = vertex.?, .fragment = fragment.? },
        };
        try make(g, &tool.pipeline, &.{
            .variant = 0,
            .stride = 0,
            .attributes = &.{},
            .topology = vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP,
            .raster = &.{},
            .depth = if (depth) &.{
                .depthTestEnable = 1,
                .depthWriteEnable = 1,
                .depthCompareOp = vk.VK_COMPARE_OP_ALWAYS,
            } else null,
            .blends = &.{},
            .colors = if (depth) &.{} else (&tool.format)[0..1],
            .depth_format = if (depth) format else vk.VK_FORMAT_UNDEFINED,
            .samples = 1,
        });
        t.made.appendAssumeCapacity(tool);
        return &tool.pipeline;
    }
};
