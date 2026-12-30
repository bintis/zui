// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const program = @import("program.zig");
const Writer = std.Io.Writer;

pub const Code = struct { program: program.Program, variants: []const []const u8 };

const magic = "ZUIPROG1";
const none = 255;

pub fn write(out: *Writer, codes: []const Code) Writer.Error!void {
    try out.writeAll(magic);
    try out.writeInt(u32, @intCast(codes.len), .little);
    for (codes) |code| {
        const shape = code.program.shape;
        try out.writeInt(u16, @intCast(code.program.name.len), .little);
        try out.writeAll(code.program.name);
        try out.writeByte(@backingInt(code.program.stage));
        try out.writeInt(u64, code.program.source, .little);
        try out.writeByte(shape.push orelse none);
        try out.writeByte(shape.base orelse none);
        try out.writeByte(@intCast(shape.bindings.len));
        for (shape.bindings) |b| {
            const row = [_]u8{ @backingInt(b.class), b.set, b.binding, b.count, b.register };
            try out.writeAll(&row);
        }
        try out.writeByte(@intCast(code.variants.len));
        for (code.variants) |bytes| {
            try out.writeInt(u32, @intCast(bytes.len), .little);
            try out.writeAll(bytes);
        }
    }
}

test "a pack holds each program with its registers and variants, little endian" {
    const bindings = [_]program.Binding{
        .{ .class = .texture, .set = 1, .binding = 3, .count = 64, .register = 5 },
        .{ .class = .bytes, .set = 1, .binding = 4, .count = 1, .register = 69 },
    };
    const codes = [_]Code{
        .{
            .program = .{
                .name = "tint.frag",
                .stage = .fragment,
                .source = 0x0102030405060708,
                .shape = .{ .bindings = &bindings, .push = 2, .variants = 2 },
            },
            .variants = &.{ "one", "four" },
        },
        .{
            .program = .{ .name = "a", .stage = .vertex, .source = 1, .shape = .{ .base = 0 } },
            .variants = &.{"x"},
        },
    };
    var buffer: [256]u8 = undefined;
    var out: Writer = .fixed(&buffer);
    try write(&out, &codes);
    const expected = magic ++ "\x02\x00\x00\x00" ++
        "\x09\x00tint.frag" ++ "\x01" ++ "\x08\x07\x06\x05\x04\x03\x02\x01" ++ "\x02\xff" ++
        "\x02" ++ "\x00\x01\x03\x40\x05" ++ "\x03\x01\x04\x01\x45" ++
        "\x02" ++ "\x03\x00\x00\x00" ++ "one" ++ "\x04\x00\x00\x00" ++ "four" ++
        "\x01\x00a" ++ "\x00" ++ "\x01\x00\x00\x00\x00\x00\x00\x00" ++ "\xff\x00" ++
        "\x00" ++ "\x01" ++ "\x01\x00\x00\x00" ++ "x";
    try std.testing.expectEqualSlices(u8, expected, out.buffered());
}
