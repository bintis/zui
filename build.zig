// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

const Backend = enum { auto, vulkan, d3d11, ca };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const backend = b.option(Backend, "backend", "Desktop rendering backend") orelse .auto;
    const os = target.result.os.tag;
    if (backend == .d3d11 and os != .windows) @panic("-Dbackend=d3d11 requires Windows");
    if (backend == .ca and os != .macos) @panic("-Dbackend=ca requires macOS");
    const shaders = b.step("test-shaders", "Check the GLSL, SPIR-V and DXBC manifest");
    for ([_][]const u8{ "src/dxbc_test.zig", "build-support/dxbc.zig" }) |path| {
        const module = b.createModule(.{
            .root_source_file = b.path(path),
            .target = b.graph.host,
            .optimize = optimize,
        });
        shaders.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module })).step);
    }
    const cpu = b.createModule(.{ .root_source_file = b.path("src/root.zig") });
    link(b, cpu, target, optimize, .auto, true);
    const contract = b.step("test-contract", "Run the scene and resource tests without Vulkan");
    contract.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = cpu })).step);
    modelTests(b, optimize);
    tools(b, optimize, backend);
    const extra = b.step("test-replay", "Check movement, rotation, timing and pixel contracts");
    const suites = [_][]const u8{ "swept", "slots", "movement", "window", "samples", "deadlines" };
    for (suites) |suite| {
        const path = b.fmt("Benchmark/native/contracts/{s}.zig", .{suite});
        const module = b.createModule(.{
            .root_source_file = b.path(path),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        module.addImport("zui", cpu);
        const run = b.addRunArtifact(b.addTest(.{ .root_module = module }));
        extra.dependOn(&run.step);
    }
    const zui = b.addModule("zui", .{ .root_source_file = b.path("src/root.zig") });
    link(b, zui, target, optimize, backend, false);
    const tests = b.addRunArtifact(b.addTest(.{ .root_module = zui }));
    const minimal = b.createModule(.{ .root_source_file = b.path("src/minimal_check.zig") });
    link(b, minimal, target, optimize, backend, false);
    const min_exe = b.addExecutable(.{ .name = "zui-minimal-check", .root_module = minimal });
    const min_run = b.addRunArtifact(min_exe);
    const test_step = b.step("test", "Run the unit tests");
    test_step.dependOn(&tests.step);
    test_step.dependOn(&min_run.step);
    const windows = b.createModule(.{ .root_source_file = b.path("src/root.zig") });
    const gnu = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu });
    link(b, windows, gnu, optimize, .vulkan, false);
    const check_windows = b.step("check-windows", "Check Windows Vulkan and D3D11 drivers");
    check_windows.dependOn(&b.addTest(.{ .root_module = windows }).step);
    const native = b.step("check-native", "Compile desktop drivers without Vulkan");
    const arm = b.resolveTargetQuery(.{ .cpu_arch = .aarch64, .os_tag = .windows, .abi = .gnu });
    for ([_]std.Build.ResolvedTarget{ gnu, arm }) |win| {
        const dx = desktop(b, win, optimize, .d3d11);
        check_windows.dependOn(dx);
        native.dependOn(dx);
    }
    const macos = b.createModule(.{ .root_source_file = b.path("src/root.zig") });
    const apple = b.resolveTargetQuery(.{ .cpu_arch = .aarch64, .os_tag = .macos });
    link(b, macos, apple, optimize, .vulkan, false);
    const check_macos = b.step("check-macos", "Compile zui for aarch64-macos");
    check_macos.dependOn(&b.addTest(.{ .root_module = macos }).step);
    const intel = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .macos });
    for ([_]std.Build.ResolvedTarget{ apple, intel }) |mac| {
        const ca = desktop(b, mac, optimize, .ca);
        native.dependOn(ca);
        check_macos.dependOn(ca);
    }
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
        link(b, module, b.resolveTargetQuery(query), optimize, .vulkan, false);
        const compile = b.addTest(.{ .root_module = module });
        compile.setLibCFile(.{ .cwd_relative = libc });
        step.dependOn(&compile.step);
    }
    const check = @import("build-support/line-limit.zig").addCheck(b);
    check.dependOn(check_windows);
    check.dependOn(check_macos);
}

fn link(
    b: *std.Build,
    zui: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    backend: Backend,
    logic: bool,
) void {
    configure(b, zui, target, optimize, backend, logic);
    const env = &b.graph.environ_map;
    if (!logic and (backend == .auto or backend == .vulkan)) {
        const vulkan = b.addTranslateC(.{
            .root_source_file = b.path("src/gpu/vulkan.h"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        if (env.get("ZUI_VULKAN_INCLUDE")) |path| vulkan.addIncludePath(.{ .cwd_relative = path });
        zui.addImport("vulkan", vulkan.createModule());
    }
    if (!logic and backend == .ca) {
        const names = [_][]const u8{ "QuartzCore", "IOSurface", "CoreGraphics", "CoreFoundation" };
        for (names) |framework| zui.linkFramework(framework, .{});
        zui.linkSystemLibrary("objc", .{});
    }
    freetype(b, zui, target);
}

fn freetype(b: *std.Build, zui: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    const env = &b.graph.environ_map;
    const desktop_linux = target.result.os.tag == .linux and !target.result.abi.isAndroid();
    if (desktop_linux) return zui.linkSystemLibrary("freetype", .{});
    const root = env.get("ZUI_FREETYPE") orelse return;
    for ([_][]const u8{ "freetype", "brotlidec", "brotlicommon" }) |name| {
        zui.addObjectFile(.{ .cwd_relative = b.fmt("{s}/lib/lib{s}.a", .{ root, name }) });
    }
}

fn configure(
    b: *std.Build,
    zui: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    backend: Backend,
    logic: bool,
) void {
    zui.resolved_target = target;
    zui.optimize = optimize;
    zui.link_libc = true;
    const opts = b.addOptions();
    opts.addOption(bool, "logic", logic);
    opts.addOption([]const u8, "renderer", @tagName(backend));
    zui.addOptions("backend_options.zig", opts);
    if (logic or backend == .d3d11 or backend == .ca) {
        zui.addOptions("vulkan_backend.zig", b.addOptions());
    }
}

fn desktop(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    backend: Backend,
) *std.Build.Step {
    const module = b.createModule(.{ .root_source_file = b.path("src/backend_check.zig") });
    configure(b, module, target, optimize, backend, false);
    const arch = @tagName(target.result.cpu.arch);
    const name = b.fmt("{s}-{s}", .{ @tagName(backend), arch });
    return &b.addObject(.{ .name = name, .root_module = module }).step;
}

fn modelTests(b: *std.Build, mode: std.builtin.Optimize) void {
    const step = b.step("test-ca", "Check the simulated CA subtree against full repaints");
    const count = b.option(u32, "model-frames", "Number of ticks after the initial frame");
    const driver = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = b.graph.host,
        .optimize = mode,
        .link_libc = true,
    });
    const flags = b.addOptions();
    flags.addOption(bool, "logic", false);
    flags.addOption([]const u8, "renderer", "test-ca");
    driver.addOptions("backend_options.zig", flags);
    driver.addOptions("vulkan_backend.zig", b.addOptions());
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

fn tools(b: *std.Build, mode: std.builtin.Optimize, chosen: Backend) void {
    const package = b.step("check-package", "Run six feature profiles from a clean package");
    const scratch = b.addTempFiles();
    for ([_][]const u8{ "build.zig", "build.zig.zon", "LICENSE" }) |file| {
        _ = scratch.addCopyFile(b.path(file), b.fmt("zui/{s}", .{file}));
    }
    for ([_][]const u8{ "src", "build-support" }) |dir| {
        _ = scratch.addCopyDirectory(b.path(dir), b.fmt("zui/{s}", .{dir}), .{});
    }
    const consumer = scratch.addCopyDirectory(b.path("Benchmark/consumer"), "app", .{
        .include_extensions = &.{ ".zig", ".zon" },
    });
    const optimization = b.fmt("-Doptimize={s}", .{@tagName(mode)});
    const option = b.fmt("-Dbackend={s}", .{@tagName(chosen)});
    const child = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "test", "-j2" });
    child.setCwd(consumer);
    child.addArgs(&.{ optimization, option, "--summary", "all" });
    child.has_side_effects = true;
    package.dependOn(&child.step);
    const direct = chosen == .d3d11 or chosen == .ca;
    for ([_][]const u8{ "test-native", "bench-native" }, 0..) |name, i| {
        const detail = if (i == 0) "Smoke test a desktop window" else "Run a desktop benchmark";
        const step = b.step(name, detail);
        const cmd = b.addSystemCommand(&.{ b.graph.zig_exe, "build", name, optimization, "-j2" });
        if (direct) cmd.addArg("-Dnative-renderer=true");
        if (i == 1) {
            cmd.addArg("--");
            cmd.addPassthruArgs();
        }
        cmd.setCwd(b.path("Benchmark/native"));
        cmd.has_side_effects = true;
        step.dependOn(&cmd.step);
    }
}
