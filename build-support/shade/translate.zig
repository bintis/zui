// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const program = @import("program.zig");
const rewriting = @import("rewrite.zig");
const Place = rewriting.Place;
const log = std.log.scoped(.shade);

const extension = ".spv";
const vertex_options = [_][]const u8{
    "--flip-vert-y",
    "--hlsl-support-nonzero-basevertex-baseinstance",
};

const Reflection = struct {
    entryPoints: []const struct { mode: []const u8 },
    textures: []const Place = &.{},
    ssbos: []const Place = &.{},
    ubos: []const Place = &.{},
};

const Job = struct {
    io: Io,
    arena: Allocator,
    tool: []const u8,
    from: []const u8,
    to: Io.Dir,

    fn translate(j: Job, name: []const u8) !program.Program {
        const file = try j.arena.print("{s}" ++ extension, .{name});
        const path = try std.fs.path.join(j.arena, &.{ j.from, file });
        const spirv = try Io.Dir.cwd().readFileAlloc(j.io, path, j.arena, .unlimited);
        const json = try j.cross(name, &.{ path, "--reflect" });
        const options: std.json.ParseOptions = .{ .ignore_unknown_fields = true };
        const found = try std.json.parseFromSliceLeaky(Reflection, j.arena, json, options);
        const stage = try j.stageOf(name, found);
        const extra: []const []const u8 = if (stage == .vertex) &vertex_options else &.{};
        const common = [_][]const u8{ path, "--hlsl", "--shader-model", "50" };
        const arguments = try std.mem.concat(j.arena, []const u8, &.{ &common, extra });
        const source = try j.cross(name, arguments);
        const places: rewriting.Places = .{
            .textures = found.textures,
            .bytes = found.ssbos,
            .constants = found.ubos,
        };
        const made = rewriting.rewrite(j.arena, source, places, stage) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return j.refuse(name, @errorName(err)),
        };
        const sheet = try j.arena.print("{s}.hlsl", .{name});
        try j.to.writeFile(j.io, .{ .sub_path = sheet, .data = made.text });
        return .{
            .name = name,
            .stage = stage,
            .source = std.hash.Wyhash.hash(0, spirv),
            .shape = made.shape,
        };
    }

    fn stageOf(j: Job, name: []const u8, found: Reflection) !program.Stage {
        const mode = if (found.entryPoints.len == 1) found.entryPoints[0].mode else "";
        if (std.mem.eql(u8, mode, "vert")) return .vertex;
        if (std.mem.eql(u8, mode, "frag")) return .fragment;
        return j.refuse(name, "not a program with one vertex or fragment entry point");
    }

    fn cross(j: Job, name: []const u8, options: []const []const u8) ![]const u8 {
        const argv = try std.mem.concat(j.arena, []const u8, &.{ &.{j.tool}, options });
        const result = std.process.run(j.arena, j.io, .{ .argv = argv }) catch |err| {
            log.err("{s} does not run: {t}", .{ j.tool, err });
            return error.ToolMissing;
        };
        const fine = result.term == .exited and result.term.exited == 0;
        return if (fine) result.stdout else j.refuse(name, result.stderr);
    }

    fn refuse(_: Job, name: []const u8, reason: []const u8) error{Refused} {
        log.err("{s}: {s}", .{ name, std.mem.trimEnd(u8, reason, "\n") });
        return error.Refused;
    }
};

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) {
        log.err("usage: shade-translate <folder of .spv files> <work folder>", .{});
        return 2;
    }
    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(io, args[2]);
    var to = try cwd.openDir(io, args[2], .{});
    defer to.close(io);
    const job: Job = .{
        .io = io,
        .arena = arena,
        .tool = init.environ_map.get("SPIRV_CROSS") orelse "spirv-cross",
        .from = args[1],
        .to = to,
    };
    const names = try sources(io, arena, args[1]);
    var programs: std.ArrayList(program.Program) = .empty;
    for (names) |name| {
        const made = job.translate(name) catch |err| switch (err) {
            error.Refused => continue,
            else => return err,
        };
        try programs.append(arena, made);
    }
    if (programs.items.len != names.len) return 1;
    var list: Io.Writer.Allocating = .init(arena);
    try std.zon.stringify.serialize(programs.items, .{}, &list.writer);
    try to.writeFile(io, .{ .sub_path = program.list_name, .data = list.written() });
    return 0;
}

fn sources(io: Io, arena: Allocator, folder: []const u8) ![]const []const u8 {
    var dir = try Io.Dir.cwd().openDir(io, folder, .{ .iterate = true });
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var entries = dir.iterate();
    while (try entries.next(io)) |entry| {
        const name = std.mem.cutSuffix(u8, entry.name, extension) orelse continue;
        try names.append(arena, try arena.dupe(u8, name));
    }
    std.mem.sort([]const u8, names.items, {}, before);
    return names.items;
}

fn before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}
