// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const desktop = @import("build-support/desktop.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const backend = b.option(desktop.Backend, "backend", "auto: src/, else desktop/") orelse .auto;
    const root: std.Build.Module.CreateOptions = .{ .root_source_file = b.path("src/root.zig") };
    const zui = if (backend == .auto) b.addModule("zui", root) else b.createModule(root);
    link(b, zui, target, optimize);
    const tests = b.addRunArtifact(b.addTest(.{ .root_module = zui }));
    const minimal = b.createModule(.{ .root_source_file = b.path("src/minimal_check.zig") });
    link(b, minimal, target, optimize);
    const min_exe = b.addExecutable(.{ .name = "zui-minimal-check", .root_module = minimal });
    const min_run = b.addRunArtifact(min_exe);
    const test_step = b.step("test", "Run the unit tests");
    test_step.dependOn(&tests.step);
    test_step.dependOn(&min_run.step);
    const windows = b.createModule(.{ .root_source_file = b.path("src/root.zig") });
    const gnu = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu });
    link(b, windows, gnu, optimize);
    const check_windows = b.step("check-windows", "Compile zui for x86_64-windows-gnu");
    check_windows.dependOn(&b.addTest(.{ .root_module = windows }).step);
    const macos = b.createModule(.{ .root_source_file = b.path("src/root.zig") });
    link(b, macos, b.resolveTargetQuery(.{ .cpu_arch = .aarch64, .os_tag = .macos }), optimize);
    const check_macos = b.step("check-macos", "Compile zui for aarch64-macos");
    check_macos.dependOn(&b.addTest(.{ .root_module = macos }).step);
    const mobile = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "check-ios", "aarch64-ios", "ZUI_IOS_LIBC" },
        .{ "check-ios-simulator", "aarch64-ios-simulator", "ZUI_IOS_SIMULATOR_LIBC" },
        .{ "check-android", "aarch64-linux-android", "ZUI_ANDROID_LIBC" },
        .{ "check-android-x86_64", "x86_64-linux-android", "ZUI_ANDROID_X86_64_LIBC" },
    };
    for (mobile) |entry| {
        const step = b.step(entry[0], b.fmt("Compile zui for {s}", .{entry[1]}));
        const libc = b.graph.environ_map.get(entry[2]) orelse {
            const message = b.fmt("{s} is not set: give the libc file", .{entry[2]});
            step.dependOn(&b.addFail(message).step);
            continue;
        };
        const query = std.Target.Query.parse(.{ .arch_os_abi = entry[1] }) catch unreachable;
        const module = b.createModule(.{ .root_source_file = b.path("src/root.zig") });
        link(b, module, b.resolveTargetQuery(query), optimize);
        const compile = b.addTest(.{ .root_module = module });
        compile.setLibCFile(.{ .cwd_relative = libc });
        step.dependOn(&compile.step);
    }
    const check = @import("build-support/line-limit.zig").addCheck(b);
    check.dependOn(check_windows);
    check.dependOn(check_macos);
    check.dependOn(desktop.addSteps(b, target, optimize, backend));
}

fn link(
    b: *std.Build,
    zui: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
) void {
    zui.resolved_target = target;
    zui.optimize = optimize;
    zui.link_libc = true;
    const vulkan = b.addTranslateC(.{
        .root_source_file = b.path("src/gpu/vulkan.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const env = &b.graph.environ_map;
    if (env.get("ZUI_VULKAN_INCLUDE")) |path| vulkan.addIncludePath(.{ .cwd_relative = path });
    zui.addImport("vulkan", vulkan.createModule());
    const desktop_linux = target.result.os.tag == .linux and !target.result.abi.isAndroid();
    if (desktop_linux) return zui.linkSystemLibrary("freetype", .{});
    const root = env.get("ZUI_FREETYPE") orelse return;
    for ([_][]const u8{ "freetype", "brotlidec", "brotlicommon" }) |name| {
        zui.addObjectFile(.{ .cwd_relative = b.fmt("{s}/lib/lib{s}.a", .{ root, name }) });
    }
}
