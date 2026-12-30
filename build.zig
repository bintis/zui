// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const desktop = @import("build-support/desktop.zig");
pub const addHeader = @import("build-support/header.zig").addHeader;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const backend = b.option(desktop.Backend, "backend", "auto: src/, else desktop/") orelse .auto;
    const root: std.Build.Module.CreateOptions = .{ .root_source_file = b.path("src/root.zig") };
    const zui = if (backend == .auto) b.addModule("zui", root) else b.createModule(root);
    link(b, zui, target, optimize);
    const direct = b.option(bool, "direct", "Give the module the headers for zui_features.direct");
    if (direct orelse false) addDirect(b, zui, target, optimize);
    const tests = b.addRunArtifact(b.addTest(.{ .root_module = zui }));
    const minimal = b.createModule(.{ .root_source_file = b.path("src/minimal_check.zig") });
    link(b, minimal, target, optimize);
    const min_exe = b.addExecutable(.{ .name = "zui-minimal-check", .root_module = minimal });
    const min_run = b.addRunArtifact(min_exe);
    const world_run = b.addRunArtifact(checkedTests(b, "world", target, optimize));
    const direct_run = b.addRunArtifact(checkedTests(b, "direct", target, optimize));
    const table_run = b.addRunArtifact(tableTests(b, target, optimize));
    const test_step = b.step("test", "Run the unit tests");
    test_step.dependOn(&tests.step);
    test_step.dependOn(&min_run.step);
    test_step.dependOn(&world_run.step);
    test_step.dependOn(&direct_run.step);
    test_step.dependOn(&table_run.step);
    const windows = b.createModule(.{ .root_source_file = b.path("src/root.zig") });
    const gnu = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu });
    link(b, windows, gnu, optimize);
    const check_windows = b.step("check-windows", "Compile zui for x86_64-windows-gnu");
    check_windows.dependOn(&b.addTest(.{ .root_module = windows }).step);
    check_windows.dependOn(&checkedTests(b, "world", gnu, optimize).step);
    check_windows.dependOn(&checkedTests(b, "direct", gnu, optimize).step);
    check_windows.dependOn(&tableTests(b, gnu, optimize).step);
    const macos = b.createModule(.{ .root_source_file = b.path("src/root.zig") });
    const arm = b.resolveTargetQuery(.{ .cpu_arch = .aarch64, .os_tag = .macos });
    link(b, macos, arm, optimize);
    const check_macos = b.step("check-macos", "Compile zui for aarch64-macos");
    check_macos.dependOn(&b.addTest(.{ .root_module = macos }).step);
    check_macos.dependOn(&checkedTests(b, "world", arm, optimize).step);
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

fn checkedTests(
    b: *std.Build,
    comptime part: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Step.Compile {
    const module = b.createModule(.{ .root_source_file = b.path("src/root.zig") });
    link(b, module, target, optimize);
    addDirect(b, module, target, optimize);
    module.addImport("zui", module);
    return b.addTest(.{
        .name = "zui-" ++ part ++ "-check",
        .root_module = module,
        .test_runner = .{ .path = b.path("src/" ++ part ++ "_check.zig"), .mode = .simple },
    });
}

fn tableTests(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Step.Compile {
    const module = b.createModule(.{ .root_source_file = b.path("src/gpu/direct/table.zig") });
    addVulkan(b, module, target, optimize);
    addDirect(b, module, target, optimize);
    return b.addTest(.{ .name = "zui-table-check", .root_module = module });
}

fn addDirect(
    b: *std.Build,
    zui: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    if (target.result.os.tag != .windows) return;
    zui.addImport("direct", addHeader(b, .{
        .file = b.path("src/gpu/direct/direct.h"),
        .target = target,
        .optimize = optimize,
    }));
}

fn addVulkan(
    b: *std.Build,
    module: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    module.resolved_target = target;
    module.optimize = optimize;
    module.link_libc = true;
    const include = b.graph.environ_map.get("ZUI_VULKAN_INCLUDE");
    module.addImport("vulkan", addHeader(b, .{
        .file = b.path("src/gpu/vulkan.h"),
        .target = target,
        .optimize = optimize,
        .include = if (include) |path| &.{.{ .cwd_relative = path }} else &.{},
    }));
}

fn link(
    b: *std.Build,
    zui: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    addVulkan(b, zui, target, optimize);
    const desktop_linux = target.result.os.tag == .linux and !target.result.abi.isAndroid();
    if (desktop_linux) return zui.linkSystemLibrary("freetype", .{});
    const root = b.graph.environ_map.get("ZUI_FREETYPE") orelse return;
    for ([_][]const u8{ "freetype", "brotlidec", "brotlicommon" }) |name| {
        zui.addObjectFile(.{ .cwd_relative = b.fmt("{s}/lib/lib{s}.a", .{ root, name }) });
    }
}
