// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Build = std.Build;
const addHeader = @import("zui").addHeader;

const Protocol = struct { rel: []const u8, name: []const u8 };

const protocols = [_]Protocol{
    .{ .rel = "stable/xdg-shell/xdg-shell.xml", .name = "xdg-shell" },
    .{
        .rel = "unstable/xdg-decoration/xdg-decoration-unstable-v1.xml",
        .name = "xdg-decoration-unstable-v1",
    },
};

const gui_libs = [_][]const u8{
    "wayland-client",
    "freetype2",
    "harfbuzz",
    "fontconfig",
    "xkbcommon",
};

fn pkgQuery(b: *Build, flag: []const u8, pkgs: []const []const u8) ![]const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    argv.append(b.allocator, "pkg-config") catch @panic("oom");
    argv.append(b.allocator, flag) catch @panic("oom");
    for (pkgs) |p| argv.append(b.allocator, p) catch @panic("oom");
    return switch (b.runFallible(argv.items, .{ .stderr_behavior = .ignore })) {
        .success => |flags| flags,
        else => error.PkgConfigFailed,
    };
}

fn addPkgConfig(
    b: *Build,
    include: ?*std.ArrayList(Build.LazyPath),
    mod: ?*Build.Module,
    pkgs: []const []const u8,
) !void {
    var it_i = std.mem.tokenizeAny(u8, try pkgQuery(b, "--cflags-only-I", pkgs), " \t\r\n");
    while (it_i.next()) |flag| if (std.mem.startsWith(u8, flag, "-I")) {
        const dir: Build.LazyPath = .{ .cwd_relative = flag[2..] };
        if (include) |list| list.append(b.allocator, dir) catch @panic("oom");
        if (mod) |m| m.addIncludePath(dir);
    };
    if (mod) |m| {
        var it_l = std.mem.tokenizeAny(u8, try pkgQuery(b, "--libs-only-L", pkgs), " \t\r\n");
        while (it_l.next()) |flag| if (std.mem.startsWith(u8, flag, "-L")) {
            const dir: Build.LazyPath = .{ .cwd_relative = flag[2..] };
            m.addLibraryPath(dir);
            m.addRPath(dir);
        };
        var it_n = std.mem.tokenizeAny(u8, try pkgQuery(b, "--libs-only-l", pkgs), " \t\r\n");
        while (it_n.next()) |flag| if (std.mem.startsWith(u8, flag, "-l")) {
            m.linkSystemLibrary(flag[2..], .{ .preferred_link_mode = .dynamic });
        };
    }
}

fn scanProtocol(b: *Build, p: Protocol, kind: []const u8, suffix: []const u8) Build.LazyPath {
    const wp = b.graph.environ_map.get("ZUI_WAYLAND_PROTOCOLS") orelse
        "/usr/share/wayland-protocols";
    const xml: Build.LazyPath = .{ .cwd_relative = b.pathJoin(&.{ wp, p.rel }) };
    const run = b.addSystemCommand(&.{ "wayland-scanner", kind });
    run.addFileArg(xml);
    return run.addOutputFileArg(b.fmt("{s}{s}", .{ p.name, suffix }));
}

fn overrideRoot(b: *Build) ?[]const u8 {
    const override = b.graph.environ_map.get("ZUI_ROOT") orelse return null;
    if (override.len == 0) return null;
    const cwd = std.Io.Dir.cwd();
    const io = b.graph.io;
    const repo = cwd.realPathFileAlloc(io, "..", b.allocator) catch return override;
    const requested = cwd.realPathFileAlloc(io, override, b.allocator) catch return override;
    return if (std.mem.eql(u8, repo, requested)) null else requested;
}

fn buildZuiModule(
    b: *Build,
    target: Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *Build.Module {
    const backend = b.option(Backend, "backend", "auto: src/, else desktop/") orelse .auto;
    const root = overrideRoot(b) orelse {
        const options = .{ .target = target, .optimize = optimize, .backend = backend };
        return b.dependency("zui", options).module("zui");
    };
    if (backend != .auto) @panic("-Dbackend needs the zui of this checkout, not ZUI_ROOT");
    const zui_mod = b.createModule(.{
        .root_source_file = .{ .cwd_relative = b.pathJoin(&.{ root, "src/root.zig" }) },
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const inc = b.graph.environ_map.get("ZUI_VULKAN_INCLUDE") orelse "";
    zui_mod.addImport("vulkan", addHeader(b, .{
        .file = .{ .cwd_relative = b.pathJoin(&.{ root, "src/gpu/vulkan.h" }) },
        .target = target,
        .optimize = optimize,
        .include = if (inc.len > 0) &.{.{ .cwd_relative = inc }} else &.{},
    }));
    return zui_mod;
}

const Backend = enum { auto, vulkan, d3d11, d3d12, ca };

pub fn build(b: *Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const zui_mod = buildZuiModule(b, target, optimize);
    const spec_mod = b.createModule(.{
        .root_source_file = b.path("src/spec.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zui", .module = zui_mod }},
    });
    const tests = b.addTest(.{ .root_module = spec_mod });
    b.step("test", "Run spec unit tests").dependOn(&b.addRunArtifact(tests).step);

    addWayland(b, zui_mod, target, optimize) catch {
        const message = "The Wayland benchmark needs pkg-config and the libraries in README.md";
        b.getInstallStep().dependOn(&b.addFail(message).step);
    };
}

fn addWayland(
    b: *Build,
    zui_mod: *Build.Module,
    target: Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) !void {
    try addPkgConfig(b, null, zui_mod, &.{"freetype2"});
    var include: std.ArrayList(Build.LazyPath) = .empty;
    try addPkgConfig(b, &include, null, &gui_libs);

    var sources: [protocols.len]Build.LazyPath = undefined;
    for (protocols, 0..) |p, i| {
        const hdr = scanProtocol(b, p, "client-header", "-client-protocol.h");
        include.append(b.allocator, hdr.dirname()) catch @panic("oom");
        sources[i] = scanProtocol(b, p, "private-code", ".c");
    }

    const c_mod = addHeader(b, .{
        .file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
        .include = include.items,
    });

    const app_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug,
        .link_libc = true,
        .imports = &.{
            .{ .name = "zui", .module = zui_mod },
            .{ .name = "c", .module = c_mod },
        },
    });
    try addPkgConfig(b, null, app_mod, &gui_libs);
    for (sources) |s| app_mod.addCSourceFile(.{ .file = s, .flags = &.{"-std=c11"} });
    if (b.graph.environ_map.get("ZUI_VULKAN_LOADER_LIB")) |vl| {
        if (vl.len > 0) app_mod.addRPath(.{ .cwd_relative = vl });
    }
    if (b.graph.environ_map.get("ZUI_DRIVER_LIB")) |dl| {
        if (dl.len > 0) app_mod.addRPath(.{ .cwd_relative = dl });
    }

    const exe = b.addExecutable(.{ .name = "zui-bench", .root_module = app_mod });
    b.installArtifact(exe);
}
