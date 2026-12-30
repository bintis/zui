// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Profile = enum { all, minimal, no_glass, no_wave, no_surfaces, no_external };
const Backend = enum { auto, vulkan, d3d11, d3d12, ca };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const backend = b.option(Backend, "backend", "Select renderer") orelse .auto;
    const dep = if (backend == .auto)
        b.dependency("zui", .{ .target = target, .optimize = optimize })
    else
        b.dependency("zui", .{ .target = target, .optimize = optimize, .backend = backend });
    const suite = b.step("test", "Run independent consumers for six feature profiles");
    const check = b.step("check", "Compile consumers without executing");
    const zui = dep.module("zui");
    for (std.enums.values(Profile)) |profile| {
        const root = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        root.addImport("zui", zui);
        const opts = b.addOptions();
        const native = backend != .auto and backend != .vulkan;
        opts.addOption(bool, "native_renderer", native);
        opts.addOption(bool, "glass", profile != .minimal and profile != .no_glass);
        opts.addOption(bool, "theme_wave", profile != .minimal and profile != .no_wave);
        opts.addOption(bool, "surfaces", profile != .minimal and profile != .no_surfaces);
        opts.addOption(bool, "external_import", profile != .minimal and profile != .no_external);
        root.addOptions("profile", opts);
        const name = b.fmt("zui-consumer-{s}", .{@tagName(profile)});
        const exe = b.addExecutable(.{ .name = name, .root_module = root });
        exe.rdynamic = true;
        b.installArtifact(exe);
        check.dependOn(&exe.step);
        suite.dependOn(&b.addRunArtifact(exe).step);
    }
}
