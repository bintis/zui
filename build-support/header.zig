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

const parts = [_][]const u8{ "c_builtins", "helpers" };
const Translator = struct { dir: Build.LazyPath, modules: [parts.len]*Build.Module };
var translator: ?Translator = null;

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
        const tool = translator orelse makeTranslator(b);
        translator = tool;
        const run = Build.Step.Run.create(b, "translate a C header");
        const suffix = b.graph.host.result.exeFileExt();
        run.addFileArg(tool.dir.path(b, b.fmt("bin/translate-c{s}", .{suffix})));
        const module = b.createModule(.{
            .root_source_file = run.addPrefixedOutputFileArg("-o=", "header.zig"),
            .target = header.target,
            .optimize = header.optimize,
            .link_libc = true,
        });
        for (parts, tool.modules) |name, part| module.addImport(name, part);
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
        run.addDirectoryArg(tool.dir);
        for (header.include) |path| {
            run.addArg("-I");
            run.addDirectoryArg(path);
        }
        return module;
    }
}

fn makeTranslator(b: *Build) Translator {
    const files = b.addWriteFiles();
    const script = files.add("build.zig", @embedFile("translate/build.zig"));
    _ = files.add("build.zig.zon", @embedFile("translate/build.zig.zon"));
    const make = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "--build-file" });
    make.addFileArg(script);
    make.addArg("--prefix");
    const dir = make.addOutputDirectoryArg("translate");
    var modules: [parts.len]*Build.Module = undefined;
    for (parts, &modules) |name, *module| {
        module.* = b.createModule(.{ .root_source_file = dir.path(b, b.fmt("{s}.zig", .{name})) });
    }
    return .{ .dir = dir, .modules = modules };
}
