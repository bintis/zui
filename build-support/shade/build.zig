// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const gnu = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu });
    const translation = b.createModule(.{
        .root_source_file = b.path("translate.zig"),
        .target = target,
        .optimize = optimize,
    });
    const translate = b.addExecutable(.{ .name = "shade-translate", .root_module = translation });
    b.installArtifact(translate);
    const compilation = b.createModule(.{
        .root_source_file = b.path("compile.zig"),
        .target = gnu,
        .optimize = optimize,
    });
    b.installArtifact(b.addExecutable(.{ .name = "shade-compile", .root_module = compilation }));
    const run = b.addRunArtifact(translate);
    run.addPassthruArgs();
    const step = b.step("translate", "Write the HLSL and the list of a folder of .spv files");
    step.dependOn(&run.step);
    const tests = b.step("test", "Run the unit tests");
    for ([_][]const u8{ "rewrite.zig", "pack.zig" }) |name| {
        const module = b.createModule(.{
            .root_source_file = b.path(name),
            .target = target,
            .optimize = optimize,
        });
        tests.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module })).step);
    }
}
