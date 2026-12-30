// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Build = std.Build;

pub const Header = struct {
    file: Build.LazyPath,
    target: Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    include: []const Build.LazyPath = &.{},
};

pub fn addHeader(b: *Build, header: Header) *Build.Module {
    if (comptime @hasDecl(Build, "addTranslateC")) {
        const step = b.addTranslateC(.{
            .root_source_file = header.file,
            .target = header.target,
            .optimize = header.optimize,
            .link_libc = true,
        });
        for (header.include) |path| step.addIncludePath(path);
        return step.createModule();
    } else {
        const package = b.lazyDependency("translate_c", .{}) orelse
            return b.createModule(.{ .root_source_file = header.file });
        const run = b.addRunArtifact(package.artifact("translate-c"));
        const module = b.createModule(.{
            .root_source_file = run.addPrefixedOutputFileArg("-o=", "header.zig"),
            .target = header.target,
            .optimize = header.optimize,
            .link_libc = true,
        });
        for ([_][]const u8{ "c_builtins", "helpers" }) |name| {
            module.addImport(name, package.module(name));
        }
        const query = header.target.query;
        if (!query.isNative()) {
            const triple = query.zigTriple(b.graph.arena) catch @panic("oom");
            const cpu = query.serializeCpuAlloc(b.graph.arena) catch @panic("oom");
            run.addArgs(&.{ b.fmt("--target={s}", .{triple}), b.fmt("-mcpu={s}", .{cpu}) });
        }
        run.addArg(b.fmt("-O={t}", .{header.optimize}));
        run.addArgs(&.{ "-lc", "-fmodule-libs", "-fdefault-init" });
        run.addPrefixedDirectoryArg("--zig-lib=", .zig_lib);
        run.addArgs(&.{ "--", "-funsigned-char", "-w" });
        run.addFileArg(header.file);
        run.addArgs(&.{ "-MD", "-MV", "-MF" });
        _ = run.addDepFileOutputArg("header.d");
        run.addArg("-resource-dir");
        run.addDirectoryArg(package.namedLazyPath("aro_resource_dir"));
        for (header.include) |path| {
            run.addArg("-I");
            run.addDirectoryArg(path);
        }
        return module;
    }
}
