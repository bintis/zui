// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Build = std.Build;
const addHeader = @import("zui").addHeader;
const Features = enum { all, minimal, no_glass, no_wave, no_surfaces, no_external };
const shaders = [_][]const u8{ "zui.vert", "filter.vert", "zui.frag", "filter.frag", "glass.frag" };

pub fn build(b: *Build) void {
    const target = b.standardTargetOptions(.{});
    const mode = b.standardOptimizeOption(.{});
    const env = &b.graph.environ_map;
    const os = target.result.os.tag;
    const offline = b.option(bool, "no-sdk", "Only check types without macOS SDK") orelse false;
    const root = env.get("ZUI_ROOT") orelse "../..";
    const zui = b.createModule(.{
        .root_source_file = path(b, root, "desktop/root.zig"),
        .target = target,
        .optimize = mode,
        .link_libc = true,
    });
    const app = b.createModule(.{
        .root_source_file = b.path("main.zig"),
        .target = target,
        .optimize = mode,
        .link_libc = true,
    });
    app.addImport("zui", zui);
    const options = b.addOptions();
    const native = b.option(bool, "native-renderer", "Select the platform renderer") orelse false;
    options.addOption(bool, "native_renderer", native);
    const twelve = b.option(bool, "d3d12", "Use Direct3D 12 as the native renderer") orelse false;
    if (twelve and !(native and os == .windows)) @panic("Native Windows renderer required");
    if (twelve) {
        const chosen = b.addOptions();
        chosen.addOption(bool, "logic", false);
        chosen.addOption([]const u8, "renderer", "d3d12");
        zui.addOptions("backend_options.zig", chosen);
    }
    const legacy = b.option(bool, "metal-parent", "Host in CAMetalLayer") orelse false;
    options.addOption(bool, "metal_parent", legacy);
    const witness = b.option(bool, "read-window", "Check the Vulkan output") orelse false;
    if (witness and native and os == .macos) @panic("Use the macOS host capture check");
    options.addOption(bool, "read_window", witness);
    const trace = b.option(bool, "trace", "Also log frame phases and allocations") orelse false;
    options.addOption(bool, "trace", trace);
    const study = b.option(bool, "heap-study", "Trace Linux allocator usage") orelse false;
    if (study and (!trace or os != .linux)) @panic("Linux with tracing required");
    options.addOption(bool, "heap_study", study);
    const check_import = b.option(bool, "check-import", "Exercise importExternal") orelse true;
    options.addOption(bool, "check_import", check_import);
    const f = b.option(Features, "profile", "Select compiled features") orelse .all;
    options.addOption(bool, "glass", f != .minimal and f != .no_glass);
    options.addOption(bool, "wave", f != .minimal and f != .no_wave);
    options.addOption(bool, "surfaces", f != .minimal and f != .no_surfaces);
    options.addOption(bool, "external", f != .minimal and f != .no_external);
    const alpha = b.option(bool, "transparent", "Prepare a transparent window") orelse false;
    options.addOption(bool, "transparent", alpha);
    if (os == .windows) {
        const n = b.option(u32, "window-images", "Requested HWND buffer count") orelse 3;
        const fifo = b.option(bool, "window-fifo", "Request FIFO on the HWND") orelse false;
        options.addOption(u32, "window_images", n);
        options.addOption(bool, "window_fifo", fifo);
    }
    const precise = b.option(bool, "precise-wake", "Use a high resolution Windows timer");
    if (os != .windows and precise == true) @panic("Windows host required");
    options.addOption(bool, "precise_wake", precise orelse false);
    const timing = b.option(bool, "present-time", "Measure Wayland") orelse false;
    if (timing and os != .linux) @panic("Wayland required");
    options.addOption(bool, "present_time", timing);
    const gpu = b.option(bool, "gpu-samples", "Pair timestamps with their frames") orelse false;
    if (gpu and native and os == .macos) @panic("GPU queries unavailable for CA");
    options.addOption(bool, "gpu_samples", gpu);
    app.addOptions("options", options);
    if (!native or os != .macos) {
        const headers = env.get("ZUI_VULKAN_INCLUDE");
        const types = addHeader(b, .{
            .file = path(b, root, "desktop/gpu/vulkan.h"),
            .target = target,
            .optimize = mode,
            .include = if (headers) |dir| &.{.{ .cwd_relative = dir }} else &.{},
        });
        zui.addImport("vulkan", types);
        if (witness or gpu) app.addImport("vulkan", types);
        const layered = native and os == .windows;
        for (shaders) |shader| {
            const dithers = layered and std.mem.endsWith(u8, shader, ".frag");
            const name = b.fmt("{s}{s}.spv", .{ shader, if (dithers) ".world" else "" });
            const file = path(b, root, b.fmt("src/shaders/{s}", .{name}));
            zui.addAnonymousImport(name, .{ .root_source_file = file });
        }
        if (layered) direct(b, root, zui, target, mode, types);
    } else {
        zui.addOptions("vulkan_backend.zig", b.addOptions());
    }
    if (os == .windows) app.linkSystemLibrary("d3d11", .{});
    if (os == .linux) {
        zui.linkSystemLibrary("freetype", .{});
        wayland(b, root, app, zui, target, mode, timing);
    } else {
        if (env.get("ZUI_FREETYPE")) |ft| {
            for ([_][]const u8{ "freetype", "brotlidec", "brotlicommon" }) |lib| {
                const file = b.fmt("lib/lib{s}.a", .{lib});
                zui.addObjectFile(path(b, ft, file));
            }
        }
        if (os == .macos and !offline) {
            for ([_][]const u8{
                "AppKit",       "QuartzCore",     "IOSurface",
                "CoreGraphics", "CoreFoundation",
            }) |fw| {
                app.linkFramework(fw, .{});
            }
            app.linkSystemLibrary("objc", .{});
        }
    }
    const exe = b.addExecutable(.{ .name = "zui-probe", .root_module = app });
    if (os == .windows) exe.subsystem = .windows;
    b.installArtifact(exe);
    const check = b.step("check-host", "Compile the native host without running it");
    const offline_host = b.addExecutable(.{ .name = "zui-host-check", .root_module = app });
    check.dependOn(&offline_host.step);
    const logic = b.createModule(.{
        .root_source_file = b.path("logic.zig"),
        .target = target,
        .optimize = mode,
        .link_libc = true,
    });
    logic.addOptions("options", options);
    logic.addImport("zui", zui);
    const cpu = b.addExecutable(.{ .name = "zui-logic", .root_module = logic });
    const replay = b.step("logic", "Build the windowless scene and diff probe");
    replay.dependOn(&b.addInstallArtifact(cpu, .{}).step);
    const cli = b.createModule(.{
        .root_source_file = b.path("compare.zig"),
        .target = target,
        .optimize = mode,
        .link_libc = true,
    });
    const compare = b.addExecutable(.{ .name = "zui-compare", .root_module = cli });
    b.installArtifact(compare);
    trials(b, exe, compare);
    const test_step = b.step("test", "Check replay and timing validation");
    const parser = b.addRunArtifact(b.addTest(.{ .root_module = cli }));
    const reader = b.addRunArtifact(b.addTest(.{ .root_module = app }));
    test_step.dependOn(&parser.step);
    test_step.dependOn(&reader.step);
}

fn path(b: *Build, root: []const u8, name: []const u8) Build.LazyPath {
    return .{ .cwd_relative = b.pathJoin(&.{ root, name }) };
}

fn direct(
    b: *Build,
    root: []const u8,
    zui: *Build.Module,
    target: Build.ResolvedTarget,
    mode: std.builtin.OptimizeMode,
    calls: *Build.Module,
) void {
    const headers = addHeader(b, .{
        .file = path(b, root, "src/gpu/direct/direct.h"),
        .target = target,
        .optimize = mode,
    });
    zui.addAnonymousImport("zui_direct", .{
        .root_source_file = path(b, root, "src/gpu/direct/table.zig"),
        .target = target,
        .optimize = mode,
        .link_libc = true,
        .imports = &.{
            .{ .name = "vulkan", .module = calls },
            .{ .name = "direct", .module = headers },
        },
    });
}

fn wayland(
    b: *Build,
    root: []const u8,
    app: *Build.Module,
    zui: *Build.Module,
    target: Build.ResolvedTarget,
    mode: std.builtin.OptimizeMode,
    timing: bool,
) void {
    const wp = b.graph.environ_map.get("ZUI_WAYLAND_PROTOCOLS") orelse
        "/usr/share/wayland-protocols";
    var folders: std.ArrayList(Build.LazyPath) = .empty;
    const arena = b.graph.arena;
    const includes = b.run(&.{
        "pkg-config",     "--cflags-only-I", "freetype2", "harfbuzz", "fontconfig",
        "wayland-client", "xkbcommon",
    });
    var dirs = std.mem.tokenizeAny(u8, includes, " \n\t");
    while (dirs.next()) |arg| {
        if (!std.mem.startsWith(u8, arg, "-I")) continue;
        folders.append(arena, .{ .cwd_relative = arg[2..] }) catch @panic("OOM");
    }
    const shared = folders.items.len;
    const protocols = [_][2][]const u8{
        .{ "stable/xdg-shell/xdg-shell.xml", "xdg-shell" },
        .{ "unstable/xdg-decoration/xdg-decoration-unstable-v1.xml", "xdg-decoration-unstable-v1" },
    };
    for (protocols) |item| {
        const hdr = b.addSystemCommand(&.{ "wayland-scanner", "client-header" });
        hdr.addFileArg(path(b, wp, item[0]));
        const dest = hdr.addOutputFileArg(b.fmt("{s}-client-protocol.h", .{item[1]}));
        folders.append(arena, dest.dirname()) catch @panic("OOM");
        const src = b.addSystemCommand(&.{ "wayland-scanner", "private-code" });
        src.addFileArg(path(b, wp, item[0]));
        app.addCSourceFile(.{ .file = src.addOutputFileArg(b.fmt("{s}.c", .{item[1]})) });
    }
    if (timing) {
        const xml = path(b, wp, "stable/presentation-time/presentation-time.xml");
        const hdr = b.addSystemCommand(&.{ "wayland-scanner", "client-header" });
        hdr.addFileArg(xml);
        const defs = addHeader(b, .{
            .file = hdr.addOutputFileArg("presentation-time-client.h"),
            .target = target,
            .optimize = mode,
            .include = folders.items[0..shared],
        });
        const src = b.addSystemCommand(&.{ "wayland-scanner", "private-code" });
        src.addFileArg(xml);
        app.addCSourceFile(.{ .file = src.addOutputFileArg("presentation-time.c") });
        app.addImport("timestamp", defs);
    }
    const api = addHeader(b, .{
        .file = path(b, root, "Benchmark/src/c.h"),
        .target = target,
        .optimize = mode,
        .include = folders.items,
    });
    const win = b.createModule(.{
        .root_source_file = path(b, root, "Benchmark/src/window.zig"),
        .target = target,
        .optimize = mode,
        .link_libc = true,
    });
    win.addImport("c", api);
    win.addImport("zui", zui);
    app.addImport("c", api);
    app.addImport("wayland_window", win);
    app.linkSystemLibrary("wayland-client", .{});
    app.linkSystemLibrary("xkbcommon", .{});
}

fn trials(b: *Build, exe: *Build.Step.Compile, compare: *Build.Step.Compile) void {
    const smoke = b.step("test-native", "Compare incremental drawing and full redraw");
    const count = b.option(u32, "smoke-frames", "Scene ticks for the smoke test") orelse 8;
    const ticks = b.fmt("{d}", .{count});
    var files: [2]Build.LazyPath = undefined;
    var prior: ?*Build.Step = null;
    for ([_][]const u8{ "verify", "reference" }, 0..) |kind, i| {
        const draw = b.addRunArtifact(exe);
        files[i] = draw.addOutputFileArg(b.fmt("{s}.csv", .{kind}));
        draw.addArgs(&.{ kind, "960", "540", "1", "0", "1", "0", "all", ticks, "60" });
        if (prior) |step| draw.step.dependOn(step);
        draw.has_side_effects = true;
        prior = &draw.step;
    }
    const check = b.addRunArtifact(compare);
    check.addArg("pixels");
    for (files) |file| check.addFileArg(file);
    check.addArg(ticks);
    check.has_side_effects = true;
    smoke.dependOn(&check.step);
    const benchmark = b.step("bench-native", "Run the native probe with the given CSV arguments");
    const probe = b.addRunArtifact(exe);
    probe.addPassthruArgs();
    probe.has_side_effects = true;
    benchmark.dependOn(&probe.step);
}
