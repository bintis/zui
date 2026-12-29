// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const port = @import("port.zig");

const Allocator = std.mem.Allocator;
const Class = port.Binding.Class;
const log = std.log.scoped(.direct);
const gpa = std.heap.c_allocator;
const magic = "FWPROG01";
const none = 255;
const own = if (builtin.os.tag == .windows) @embedFile("../../shaders/direct.bin") else "";
const classes = [_]Class{ .texture, .sampler, .constants, .bytes };

pub const Error = error{ BadPrograms, OutOfMemory };

const Reader = struct {
    bytes: []const u8,

    fn take(r: *Reader, count: usize) ![]const u8 {
        if (count > r.bytes.len) return error.BadPrograms;
        defer r.bytes = r.bytes[count..];
        return r.bytes[0..count];
    }

    fn number(r: *Reader, comptime T: type) !T {
        const taken = try r.take(@sizeOf(T));
        return std.mem.readInt(T, taken[0..@sizeOf(T)], .little);
    }

    fn register(r: *Reader) !?u8 {
        const given = try r.number(u8);
        return if (given == none) null else given;
    }

    fn binding(r: *Reader) !port.Binding {
        const class = try r.number(u8);
        if (class >= classes.len) return error.BadPrograms;
        const made: port.Binding = .{
            .class = classes[class],
            .set = try r.number(u8),
            .binding = try r.number(u8),
            .count = try r.number(u8),
            .register = try r.number(u8),
        };
        const known = made.set < port.sets_most and made.binding < port.bindings_most;
        return if (known and made.count > 0) made else error.BadPrograms;
    }

    fn program(r: *Reader, arena: Allocator) !port.Program {
        const name = try r.take(try r.number(u16));
        const stage: port.Stage = switch (try r.number(u8)) {
            0 => .vertex,
            1 => .fragment,
            else => return error.BadPrograms,
        };
        const source = try r.number(u64);
        const push_register = try r.register();
        const base_register = try r.register();
        const bindings = try arena.alloc(port.Binding, try r.number(u8));
        for (bindings) |*one| one.* = try r.binding();
        const variants = try arena.alloc([]const u8, try r.number(u8));
        if (variants.len == 0) return error.BadPrograms;
        for (variants) |*variant| variant.* = try r.take(try r.number(u32));
        return .{
            .name = name,
            .stage = stage,
            .source = source,
            .variants = variants,
            .bindings = bindings,
            .push_register = push_register,
            .base_register = base_register,
        };
    }
};

pub const Pack = struct {
    arena: std.heap.ArenaAllocator,
    programs: []const port.Program,

    pub fn read(child: Allocator, bytes: []const u8) Error!Pack {
        var arena: std.heap.ArenaAllocator = .init(child);
        errdefer arena.deinit();
        var r: Reader = .{ .bytes = bytes };
        if (!std.mem.eql(u8, try r.take(magic.len), magic)) return error.BadPrograms;
        const count = try r.number(u32);
        if (count > r.bytes.len) return error.BadPrograms;
        const programs = try arena.allocator().alloc(port.Program, count);
        for (programs) |*program| program.* = try r.program(arena.allocator());
        if (r.bytes.len != 0) return error.BadPrograms;
        return .{ .arena = arena, .programs = programs };
    }

    pub fn close(p: *Pack) void {
        p.arena.deinit();
    }
};

var packs: std.ArrayList(Pack) = .empty;
var owned = false;

pub fn add(bytes: []const u8) Error!void {
    var pack: Pack = try .read(gpa, bytes);
    errdefer pack.close();
    try packs.append(gpa, pack);
}

pub fn addOwn() Error!void {
    if (owned) return;
    try add(own);
    owned = true;
}

pub fn named(name: []const u8) ?*const port.Program {
    for (packs.items) |*pack| for (pack.programs) |*program| {
        if (std.mem.eql(u8, program.name, name)) return program;
    };
    return null;
}

pub fn from(code: []const u8) ?*const port.Program {
    const source = std.hash.Wyhash.hash(0, code);
    for (packs.items) |*pack| for (pack.programs) |*program| {
        if (program.source == source) return program;
    };
    log.err("no program for the SPIR-V code of {d} bytes, hash {x}", .{ code.len, source });
    return null;
}

const testing = std.testing;

const sample = magic ++ "\x01\x00\x00\x00" ++
    "\x06\x00a.vert\x00\x08\x07\x06\x05\x04\x03\x02\x01\xff\x03" ++
    "\x01\x02\x01\x05\x40\x07" ++
    "\x02\x03\x00\x00\x00one\x02\x00\x00\x00up";

test "a pack gives its programs with their registers, bindings and variants" {
    var pack: Pack = try .read(testing.allocator, sample);
    defer pack.close();
    try testing.expectEqual(1, pack.programs.len);
    const program = &pack.programs[0];
    try testing.expectEqualStrings("a.vert", program.name);
    try testing.expectEqual(port.Stage.vertex, program.stage);
    try testing.expectEqual(0x0102030405060708, program.source);
    try testing.expectEqual(null, program.push_register);
    try testing.expectEqual(3, program.base_register.?);
    const wanted: port.Binding = .{
        .class = .constants,
        .set = 1,
        .binding = 5,
        .count = 64,
        .register = 7,
    };
    try testing.expectEqual(wanted, program.bindings[0]);
    try testing.expectEqual(2, program.variants.len);
    try testing.expectEqualStrings("one", program.variants[0]);
    try testing.expectEqualStrings("up", program.variants[1]);
}

test "a pack that is cut, longer than its programs or of another kind is refused" {
    for (0..sample.len) |length| {
        const cut = Pack.read(testing.allocator, sample[0..length]);
        try testing.expectError(error.BadPrograms, cut);
    }
    try testing.expectError(error.BadPrograms, Pack.read(testing.allocator, sample ++ "x"));
    try testing.expectError(error.BadPrograms, Pack.read(testing.allocator, "x" ++ sample[1..]));
}
