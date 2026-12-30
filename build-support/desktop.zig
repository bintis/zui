// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const addHeader = @import("header.zig").addHeader;
const Build = std.Build;
const Target = Build.ResolvedTarget;
const Mode = std.builtin.OptimizeMode;

pub const Backend = enum { auto, vulkan, d3d11, d3d12, ca };

const shaders = [_][]const u8{ "zui.vert", "filter.vert", "zui.frag", "filter.frag", "glass.frag" };

pub fn addSteps(b: *Build, target: Target, mode: Mode, chosen: Backend) *Build.Step {
    const backend: Backend = if (chosen == .auto) .vulkan else chosen;
    const os = target.result.os.tag;
    if (direct(backend) and os != .windows) @panic("-Dbackend=d3d11 and d3d12 require Windows");
    if (backend == .ca and os != .macos) @panic("-Dbackend=ca requires macOS");
    const root: Build.Module.CreateOptions = .{ .root_source_file = b.path("desktop/root.zig") };
    const zui = if (chosen == .auto) b.createModule(root) else b.addModule("zui", root);
    link(b, zui, target, mode, backend, false);
    const unit = b.step("test-desktop", "Run the unit tests of desktop/ with the chosen backend");
    unit.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = zui })).step);
    const minimal = b.createModule(.{ .root_source_file = b.path("desktop/minimal_check.zig") });
    link(b, minimal, target, mode, backend, false);
    const least = b.addExecutable(.{ .name = "zui-desktop-minimal-check", .root_module = minimal });
    unit.dependOn(&b.addRunArtifact(least).step);
    const cpu = b.createModule(root);
    link(b, cpu, target, mode, .vulkan, true);
    const contract = b.step("test-contract", "Run the scene and resource tests without Vulkan");
    contract.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = cpu })).step);
    replayTests(b, target, mode, cpu);
    modelTests(b, mode);
    tools(b, mode, chosen);
    return checks(b, mode);
}

fn checks(b: *Build, mode: Mode) *Build.Step {
    const all = b.step("check-desktop", "Compile desktop/ for each platform and backend");
    const native = b.step("check-native", "Compile the desktop driver without Vulkan");
    all.dependOn(native);
    const queries = [_]struct { std.Target.Query, Backend }{
        .{ .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu }, .vulkan },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .macos }, .vulkan },
        .{ .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu }, .d3d11 },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .windows, .abi = .gnu }, .d3d11 },
        .{ .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu }, .d3d12 },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .windows, .abi = .gnu }, .d3d12 },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .macos }, .ca },
        .{ .{ .cpu_arch = .x86_64, .os_tag = .macos }, .ca },
    };
    for (queries) |entry| {
        const query, const backend = entry;
        const target = b.resolveTargetQuery(query);
        const module = b.createModule(.{ .root_source_file = b.path("desktop/backend_check.zig") });
        if (backend == .ca) {
            _ = configure(b, module, target, mode, backend, false);
            const arch = @tagName(target.result.cpu.arch);
            const name = b.fmt("{s}-{s}", .{ @tagName(backend), arch });
            native.dependOn(&b.addObject(.{ .name = name, .root_module = module }).step);
            continue;
        }
        const tests = b.createModule(.{ .root_source_file = b.path("desktop/root.zig") });
        for ([_]*Build.Module{ module, tests }) |root| {
            link(b, root, target, mode, backend, false);
            all.dependOn(&b.addTest(.{ .root_module = root }).step);
        }
    }
    return all;
}

fn link(
    b: *Build,
    zui: *Build.Module,
    target: Target,
    mode: Mode,
    backend: Backend,
    logic: bool,
) void {
    const core = configure(b, zui, target, mode, backend, logic);
    const env = &b.graph.environ_map;
    if (!logic and backend != .ca) {
        const headers = env.get("ZUI_VULKAN_INCLUDE");
        const calls = addHeader(b, .{
            .file = b.path("desktop/gpu/vulkan.h"),
            .target = target,
            .optimize = mode,
            .include = if (headers) |path| &.{.{ .cwd_relative = path }} else &.{},
        });
        for ([_]*Build.Module{ zui, core }) |module| module.addImport("vulkan", calls);
        for (shaders) |shader| {
            const dithers = direct(backend) and std.mem.endsWith(u8, shader, ".frag");
            const name = b.fmt("{s}{s}.spv", .{ shader, if (dithers) ".world" else "" });
            const file = b.path(b.fmt("src/shaders/{s}", .{name}));
            zui.addAnonymousImport(name, .{ .root_source_file = file });
        }
        const header = b.path("src/gpu/direct/direct.h");
        if (direct(backend)) addDirect(b, core, header, target, mode);
    }
    if (!logic and backend == .ca) {
        const names = [_][]const u8{ "QuartzCore", "IOSurface", "CoreGraphics", "CoreFoundation" };
        for (names) |framework| zui.linkFramework(framework, .{});
        zui.linkSystemLibrary("objc", .{});
    }
    freetype(b, zui, target);
}

fn direct(backend: Backend) bool {
    return backend == .d3d11 or backend == .d3d12;
}

pub fn addCore(
    b: *Build,
    zui: *Build.Module,
    file: Build.LazyPath,
    target: Target,
    mode: Mode,
) *Build.Module {
    const core = b.createModule(.{
        .root_source_file = file,
        .target = target,
        .optimize = mode,
        .link_libc = true,
    });
    zui.addImport("zui_core", core);
    return core;
}

pub fn addDirect(
    b: *Build,
    module: *Build.Module,
    header: Build.LazyPath,
    target: Target,
    mode: Mode,
) void {
    module.addImport("direct", addHeader(b, .{
        .file = header,
        .target = target,
        .optimize = mode,
    }));
}

fn freetype(b: *Build, zui: *Build.Module, target: Target) void {
    const env = &b.graph.environ_map;
    const linux = target.result.os.tag == .linux and !target.result.abi.isAndroid();
    if (linux) return zui.linkSystemLibrary("freetype", .{});
    const root = env.get("ZUI_FREETYPE") orelse return;
    for ([_][]const u8{ "freetype", "brotlidec", "brotlicommon" }) |name| {
        zui.addObjectFile(.{ .cwd_relative = b.fmt("{s}/lib/lib{s}.a", .{ root, name }) });
    }
}

fn configure(
    b: *Build,
    zui: *Build.Module,
    target: Target,
    mode: Mode,
    backend: Backend,
    logic: bool,
) *Build.Module {
    zui.resolved_target = target;
    zui.optimize = mode;
    zui.link_libc = true;
    const opts = b.addOptions();
    opts.addOption(bool, "logic", logic);
    opts.addOption([]const u8, "renderer", @tagName(backend));
    zui.addOptions("backend_options.zig", opts);
    if (logic or backend == .ca) zui.addOptions("vulkan_backend.zig", b.addOptions());
    return addCore(b, zui, b.path("src/core.zig"), target, mode);
}

fn replayTests(b: *Build, target: Target, mode: Mode, cpu: *Build.Module) void {
    const step = b.step("test-replay", "Check movement, rotation, timing and pixel contracts");
    const suites = [_][]const u8{ "swept", "slots", "movement", "window", "samples", "deadlines" };
    for (suites) |suite| {
        const path = b.fmt("Benchmark/native/contracts/{s}.zig", .{suite});
        const module = b.createModule(.{
            .root_source_file = b.path(path),
            .target = target,
            .optimize = mode,
            .link_libc = true,
        });
        module.addImport("zui", cpu);
        step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module })).step);
    }
}

fn modelTests(b: *Build, mode: Mode) void {
    const step = b.step("test-ca", "Check the simulated CA subtree against full repaints");
    const count = b.option(u32, "model-frames", "Number of ticks after the initial frame");
    const driver = b.createModule(.{
        .root_source_file = b.path("desktop/root.zig"),
        .target = b.graph.host,
        .optimize = mode,
        .link_libc = true,
    });
    const flags = b.addOptions();
    flags.addOption(bool, "logic", false);
    flags.addOption([]const u8, "renderer", "test-ca");
    driver.addOptions("backend_options.zig", flags);
    driver.addOptions("vulkan_backend.zig", b.addOptions());
    _ = addCore(b, driver, b.path("src/core.zig"), b.graph.host, mode);
    freetype(b, driver, b.graph.host);
    const root = b.createModule(.{
        .root_source_file = b.path("Benchmark/native/model.zig"),
        .target = b.graph.host,
        .optimize = mode,
        .link_libc = true,
    });
    const options = b.addOptions();
    options.addOption(bool, "trace", false);
    options.addOption(u32, "frames", count orelse 3);
    const samples = b.option([]const u8, "model-gold", "Save CA reference samples at this prefix");
    options.addOption([]const u8, "model_gold", samples orelse "");
    root.addOptions("options", options);
    root.addImport("zui", driver);
    const unit = b.addTest(.{ .root_module = driver });
    step.dependOn(&b.addRunArtifact(unit).step);
    const test_ca = b.addTest(.{ .root_module = root });
    step.dependOn(&b.addRunArtifact(test_ca).step);
}

fn tools(b: *Build, mode: Mode, chosen: Backend) void {
    const package = b.step("check-package", "Run six feature profiles from a clean package");
    const scratch = b.addTempFiles();
    for ([_][]const u8{ "build.zig", "build.zig.zon", "LICENSE" }) |file| {
        _ = scratch.addCopyFile(b.path(file), b.fmt("zui/{s}", .{file}));
    }
    for ([_][]const u8{ "src", "desktop", "build-support" }) |dir| {
        _ = scratch.addCopyDirectory(b.path(dir), b.fmt("zui/{s}", .{dir}), .{});
    }
    const consumer = scratch.addCopyDirectory(b.path("Benchmark/consumer"), "app", .{
        .include_extensions = &.{ ".zig", ".zon" },
    });
    const optimization = b.fmt("-Doptimize={s}", .{@tagName(mode)});
    const option = b.fmt("-Dbackend={s}", .{@tagName(chosen)});
    const child = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "test", "-j2", "--build-file" });
    child.addFileArg(consumer.path(b, "build.zig"));
    child.setCwd(b.path("."));
    child.addArgs(&.{ optimization, option, "--summary", "all" });
    child.setEnvironmentVariable("ZIG_LOCAL_PKG_DIR", ".zig-cache/packages");
    child.has_side_effects = true;
    package.dependOn(&child.step);
    const native = chosen != .auto and chosen != .vulkan;
    for ([_][]const u8{ "test-native", "bench-native" }, 0..) |name, i| {
        const detail = if (i == 0) "Smoke test a desktop window" else "Run a desktop benchmark";
        const step = b.step(name, detail);
        const cmd = b.addSystemCommand(&.{ b.graph.zig_exe, "build", name, optimization, "-j2" });
        if (native) cmd.addArg("-Dnative-renderer=true");
        if (chosen == .d3d12) cmd.addArg("-Dd3d12=true");
        if (i == 1) {
            cmd.addArg("--");
            cmd.addPassthruArgs();
        }
        cmd.setCwd(b.path("Benchmark/native"));
        cmd.has_side_effects = true;
        step.dependOn(&cmd.step);
    }
}
