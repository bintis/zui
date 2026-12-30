// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const program = @import("program.zig");
const pack = @import("pack.zig");
const log = std.log.scoped(.shade);

const library_name = "d3dcompiler_47.dll";
const optimize_most = 0x8000;
const columns_first = 0x10;
const strip_reflection = 0x1;
const strip_debug = 0x2;

const Blob = extern struct {
    const Table = extern struct {
        query: *const anyopaque,
        keep: *const anyopaque,
        release: *const fn (*Blob) callconv(.winapi) u32,
        pointer: *const fn (*Blob) callconv(.winapi) [*]const u8,
        size: *const fn (*Blob) callconv(.winapi) usize,
    };
    table: *const Table,

    fn bytes(b: *Blob) []const u8 {
        return b.table.pointer(b)[0..b.table.size(b)];
    }

    fn drop(b: *Blob) void {
        _ = b.table.release(b);
    }
};

const Macro = extern struct {
    name: ?[*:0]const u8 = null,
    value: ?[*:0]const u8 = null,
};

const Compile = *const fn (
    source: [*]const u8,
    size: usize,
    name: ?[*:0]const u8,
    macros: ?[*]const Macro,
    include: ?*anyopaque,
    entry: [*:0]const u8,
    target: [*:0]const u8,
    flags: u32,
    effect_flags: u32,
    code: *?*Blob,
    notes: *?*Blob,
) callconv(.winapi) i32;

const Strip = *const fn (
    code: [*]const u8,
    size: usize,
    flags: u32,
    bare: *?*Blob,
) callconv(.winapi) i32;

extern "kernel32" fn LoadLibraryA(name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(
    library: *anyopaque,
    name: [*:0]const u8,
) callconv(.winapi) ?*const anyopaque;

const Compiler = struct {
    compile: Compile,
    strip: Strip,

    fn open() !Compiler {
        const library = LoadLibraryA(library_name) orelse return error.CompilerMissing;
        const compile = GetProcAddress(library, "D3DCompile") orelse return error.CompilerMissing;
        const strip = GetProcAddress(library, "D3DStripShader") orelse
            return error.CompilerMissing;
        return .{ .compile = @ptrCast(@alignCast(compile)), .strip = @ptrCast(@alignCast(strip)) };
    }
};

const Failure = error{ OutOfMemory, Refused };

const Job = struct {
    program: program.Program,
    variants: []const []const u8 = &.{},
    failure: ?[]const u8 = null,

    fn run(j: *Job, compiler: Compiler, io: Io, arena: Allocator, from: Io.Dir) void {
        j.variants = j.build(compiler, io, arena, from) catch |err| {
            if (j.failure == null) j.failure = @errorName(err);
            return;
        };
    }

    fn build(
        j: *Job,
        compiler: Compiler,
        io: Io,
        arena: Allocator,
        from: Io.Dir,
    ) ![]const []const u8 {
        const name = try arena.printSentinel("{s}.hlsl", .{j.program.name}, 0);
        const source = try from.readFileAlloc(io, name, arena, .unlimited);
        const variants = try arena.alloc([]const u8, j.program.shape.variants);
        for (variants, 0..) |*variant, value| {
            const whole = try j.compile(compiler, arena, name, source, value);
            defer whole.drop();
            var stripped: ?*Blob = null;
            const code = whole.bytes();
            const flags = strip_reflection | strip_debug;
            const result = compiler.strip(code.ptr, code.len, flags, &stripped);
            const bare = stripped orelse return j.fail(arena, "D3DStripShader", result);
            defer bare.drop();
            variant.* = try arena.dupe(u8, bare.bytes());
        }
        return variants;
    }

    fn compile(
        j: *Job,
        compiler: Compiler,
        arena: Allocator,
        name: [*:0]const u8,
        source: []const u8,
        value: usize,
    ) !*Blob {
        const digits = try arena.printSentinel("{d}", .{value}, 0);
        const macros = [_]Macro{ .{ .name = program.constant, .value = digits.ptr }, .{} };
        const target: [*:0]const u8 = switch (j.program.stage) {
            .vertex => "vs_5_0",
            .fragment => "ps_5_0",
        };
        var code: ?*Blob = null;
        var notes: ?*Blob = null;
        const result = compiler.compile(
            source.ptr,
            source.len,
            name,
            &macros,
            null,
            "main",
            target,
            optimize_most | columns_first,
            0,
            &code,
            &notes,
        );
        defer if (notes) |blob| blob.drop();
        if (result >= 0) if (code) |blob| return blob;
        const blob = notes orelse return j.fail(arena, "D3DCompile", result);
        j.failure = try arena.dupe(u8, std.mem.trimEnd(u8, blob.bytes(), "\x00\r\n"));
        return error.Refused;
    }

    fn fail(j: *Job, arena: Allocator, call: []const u8, result: i32) Failure {
        const code: u32 = @bitCast(result);
        j.failure = arena.print("{s} returned 0x{x:0>8}", .{ call, code }) catch |err| return err;
        return error.Refused;
    }
};

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) {
        log.err("usage: shade-compile <work folder> <pack file>", .{});
        return 2;
    }
    const compiler = Compiler.open() catch |err| {
        log.err("{s}: {t}", .{ library_name, err });
        return 1;
    };
    const cwd = Io.Dir.cwd();
    var from = try cwd.openDir(io, args[1], .{});
    defer from.close(io);
    const programs = try readList(io, arena, from);
    const jobs = try arena.alloc(Job, programs.len);
    var group: Io.Group = .init;
    for (jobs, programs) |*job, each| {
        job.* = .{ .program = each };
        group.async(io, Job.run, .{ job, compiler, io, arena, from });
    }
    try group.await(io);
    var codes: std.ArrayList(pack.Code) = .empty;
    for (jobs) |job| {
        if (job.failure) |failure| {
            log.err("{s}: {s}", .{ job.program.name, failure });
            continue;
        }
        try codes.append(arena, .{ .program = job.program, .variants = job.variants });
    }
    var out: Io.Writer.Allocating = .init(arena);
    try pack.write(&out.writer, codes.items);
    try cwd.writeFile(io, .{ .sub_path = args[2], .data = out.written() });
    log.info("{d} of {d} programs, {d} bytes", .{ codes.items.len, jobs.len, out.written().len });
    return @intFromBool(codes.items.len != jobs.len);
}

fn readList(io: Io, arena: Allocator, from: Io.Dir) ![]const program.Program {
    const name = program.list_name;
    const text = try from.readFileAllocOptions(io, name, arena, .unlimited, .of(u8), 0);
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice([]const program.Program, .{
        .gpa = arena,
        .arena = arena,
        .source = text,
        .diagnostics = &diagnostics,
    }) catch |err| {
        if (err == error.ParseZon) diagnostics.log(name);
        return err;
    };
}
