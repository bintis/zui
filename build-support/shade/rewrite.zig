// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const program = @import("program.zig");
const Allocator = std.mem.Allocator;
const Class = program.Class;
const Names = std.StringHashMapUnmanaged(u32);

pub const Place = struct { set: u8 = 0, binding: u8 = 0 };

pub const Places = struct {
    textures: []const Place = &.{},
    bytes: []const Place = &.{},
    constants: []const Place = &.{},
};

pub const Rewritten = struct { text: []const u8, shape: program.Shape };

pub const Failure = error{
    OutOfMemory,
    UnknownResource,
    PlacesDiffer,
    TooManyRegisters,
    UnknownConstant,
    NoPosition,
};

const mark = " : register(";
const constants_prefix = "SPIRV_CROSS_CONSTANT_ID_";
const base_block = "SPIRV_Cross_VertexInfo";
const derivatives = [_][]const u8{ "fwidth(", "ddx(", "ddy(", ".Sample(", ".SampleBias(" };
const kinds = [_]struct { []const u8, Class }{
    .{ "Texture", .texture },
    .{ "Sampler", .sampler },
    .{ "ByteAddressBuffer ", .bytes },
    .{ "cbuffer ", .constants },
};
const banks = [_]struct { letter: u8, most: usize }{
    .{ .letter = 't', .most = 128 },
    .{ .letter = 's', .most = 16 },
    .{ .letter = 'b', .most = 12 },
};

const base_register = 12;
const push_register = 13;

const Declared = struct {
    class: Class,
    head: []const u8,
    name: []const u8,
    count: u8,
    number: ?u8,
};

const Resource = struct {
    const Role = enum(u8) { bound, push, base };
    role: Role,
    class: Class,
    place: Place,
    count: u8,
    head: []const u8,
    line: usize,

    fn before(_: void, a: Resource, b: Resource) bool {
        return std.mem.order(u8, &a.key(), &b.key()) == .lt;
    }

    fn key(r: Resource) [3]u8 {
        return .{ @backingInt(r.role), r.place.set, r.place.binding };
    }

    fn bank(r: Resource) usize {
        return switch (r.class) {
            .texture, .bytes => 0,
            .sampler => 1,
            .constants => 2,
        };
    }
};

const Call = struct {
    before: []const u8,
    sampler: []const u8,
    at: []const u8,
    bias: ?[]const u8,
    after: []const u8,
};

pub fn rewrite(
    arena: Allocator,
    source: []const u8,
    places: Places,
    stage: program.Stage,
) Failure!Rewritten {
    const single = try oneSampler(arena, source);
    const bound = try bind(arena, single, places);
    const steered = try explicitGradients(arena, bound.text);
    const limited = try boundLoops(arena, steered);
    return .{ .text = try positionFirst(arena, limited, stage), .shape = bound.shape };
}

fn oneSampler(arena: Allocator, source: []const u8) Failure![]const u8 {
    var text = source;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        const d = try declared(line) orelse continue;
        if (d.class == .sampler and d.count > 1) text = try withoutIndex(arena, text, d.name);
    }
    return text;
}

fn withoutIndex(arena: Allocator, text: []const u8, name: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var at: usize = 0;
    while (findName(text, at, name)) |start| {
        const end = start + name.len;
        try out.appendSlice(arena, text[at..end]);
        at = end + indexLength(text[end..]);
    }
    try out.appendSlice(arena, text[at..]);
    return out.items;
}

fn indexLength(text: []const u8) usize {
    if (text.len == 0 or text[0] != '[') return 0;
    var depth: usize = 0;
    for (text, 1..) |c, length| {
        depth += @intFromBool(c == '[');
        depth -= @intFromBool(c == ']');
        if (depth == 0) return length;
    }
    return 0;
}

fn bind(arena: Allocator, source: []const u8, places: Places) Failure!Rewritten {
    const uses = try countNames(arena, source);
    const lines = try split(arena, source);
    var shape: program.Shape = .{ .variants = try countVariants(uses) };
    var left = places;
    var texture: Place = .{};
    var found: std.ArrayList(Resource) = .empty;
    for (lines, 0..) |line, at| {
        const d = try declared(line) orelse continue;
        const block = d.class == .constants;
        const end = if (block) try blockEnd(lines, at) else at;
        const role: Resource.Role = if (d.number != null)
            .bound
        else if (std.mem.eql(u8, d.name, base_block)) .base else .push;
        if (role == .bound and d.class == .texture) texture = try take(&left.textures);
        const place: Place = if (role != .bound) .{} else switch (d.class) {
            .texture, .sampler => texture,
            .bytes => try take(&left.bytes),
            .constants => try take(&left.constants),
        };
        if (d.number) |number| if (number != place.binding) return error.PlacesDiffer;
        const used = if (block) readsAny(lines[at + 1 .. end], uses) else uses.get(d.name).? > 1;
        if (!used) {
            @memset(lines[at .. end + 1], "");
            continue;
        }
        try found.append(arena, .{
            .role = role,
            .class = d.class,
            .place = place,
            .count = d.count,
            .head = d.head,
            .line = at,
        });
    }
    if (left.textures.len + left.bytes.len + left.constants.len != 0) return error.PlacesDiffer;
    std.mem.sort(Resource, found.items, {}, Resource.before);
    var next: [banks.len]usize = @splat(0);
    var bindings: std.ArrayList(program.Binding) = .empty;
    for (found.items) |r| {
        const bank = r.bank();
        const register: u8 = switch (r.role) {
            .push => push_register,
            .base => base_register,
            .bound => @intCast(next[bank]),
        };
        if (r.role == .bound) next[bank] += r.count;
        if (next[bank] > banks[bank].most) return error.TooManyRegisters;
        const tail: []const u8 = if (r.class == .constants) "" else ";";
        const parts = .{ r.head, mark, banks[bank].letter, register, tail };
        lines[r.line] = try arena.print("{s}{s}{c}{d}){s}", parts);
        switch (r.role) {
            .bound => try bindings.append(arena, .{
                .class = r.class,
                .set = r.place.set,
                .binding = r.place.binding,
                .count = r.count,
                .register = register,
            }),
            .push => {
                if (shape.push != null) return error.UnknownResource;
                shape.push = register;
            },
            .base => shape.base = register,
        }
    }
    shape.bindings = bindings.items;
    return .{ .text = try std.mem.join(arena, "\n", lines), .shape = shape };
}

fn take(list: *[]const Place) Failure!Place {
    if (list.*.len == 0) return error.PlacesDiffer;
    const place = list.*[0];
    list.* = list.*[1..];
    return place;
}

fn countVariants(uses: Names) Failure!u8 {
    var names = uses.keyIterator();
    while (names.next()) |name| {
        if (!std.mem.startsWith(u8, name.*, constants_prefix)) continue;
        if (!std.mem.eql(u8, name.*, program.constant)) return error.UnknownConstant;
    }
    return if (uses.contains(program.constant)) program.covers else 1;
}

fn declared(line: []const u8) Failure!?Declared {
    const at = std.mem.find(u8, line, mark);
    if (at == null and !std.mem.startsWith(u8, line, "cbuffer ")) return null;
    const head = line[0 .. at orelse line.len];
    const class = for (kinds) |kind| {
        if (std.mem.startsWith(u8, head, kind[0])) break kind[1];
    } else return error.UnknownResource;
    _, const named = std.mem.cutScalarLast(u8, head, ' ') orelse return error.UnknownResource;
    const name = named[0 .. std.mem.findScalar(u8, named, '[') orelse named.len];
    const index = std.mem.trim(u8, named[name.len..], "[]");
    const count = if (index.len == 0) 1 else try digits(index);
    const number = if (at) |start| try registerNumber(line[start + mark.len ..]) else null;
    return .{ .class = class, .head = head, .name = name, .count = count, .number = number };
}

fn registerNumber(text: []const u8) Failure!u8 {
    const inside, _ = std.mem.cutScalar(u8, text, ')') orelse return error.UnknownResource;
    if (inside.len == 0) return error.UnknownResource;
    return digits(inside[1..]);
}

fn digits(text: []const u8) Failure!u8 {
    return std.fmt.parseInt(u8, text, 10) catch error.UnknownResource;
}

fn blockEnd(lines: []const []const u8, start: usize) Failure!usize {
    for (lines[start..], start..) |line, at| {
        if (std.mem.eql(u8, line, "};")) return at;
    }
    return error.UnknownResource;
}

fn readsAny(members: []const []const u8, uses: Names) bool {
    for (members) |line| {
        const end = std.mem.findAny(u8, line, "[:;") orelse continue;
        const member = std.mem.trimEnd(u8, line[0..end], " ");
        _, const name = std.mem.cutScalarLast(u8, member, ' ') orelse continue;
        const count = uses.get(name) orelse 0;
        if (count > 1) return true;
    }
    return false;
}

fn explicitGradients(arena: Allocator, source: []const u8) ![]const u8 {
    const lines = try split(arena, source);
    var header: []const u8 = "";
    for (lines, 0..) |line, at| {
        if (line.len != 0 and inName(line[0])) header = line;
        const word = std.mem.trimStart(u8, line, " ");
        if (!std.mem.startsWith(u8, word, "switch (")) continue;
        const indent = line[0 .. line.len - word.len];
        var found: ?[]const u8 = null;
        for (lines[at + 1 ..]) |*inner| {
            if (closes(inner.*, indent)) break;
            const call = implicitSample(inner.*) orelse continue;
            if (findName(header, 0, call.at) == null) continue;
            if (found) |known| if (!std.mem.eql(u8, known, call.at)) continue;
            found = call.at;
            inner.* = try explicitSample(arena, call);
        }
        const name = found orelse continue;
        lines[at] = try arena.print(
            "{0s}float2 {1s}_across = ddx({1s}.xy);\n{0s}float2 {1s}_down = ddy({1s}.xy);\n" ++
                "{0s}[forcecase]\n{2s}",
            .{ indent, name, line },
        );
    }
    return std.mem.join(arena, "\n", lines);
}

fn implicitSample(line: []const u8) ?Call {
    const methods = [_]struct { []const u8, usize }{ .{ ".Sample(", 2 }, .{ ".SampleBias(", 3 } };
    for (methods) |method| {
        const before, const rest = std.mem.cut(u8, line, method[0]) orelse continue;
        const inside, const after = std.mem.cutScalar(u8, rest, ')') orelse return null;
        var words: [3][]const u8 = undefined;
        var count: usize = 0;
        var parts = std.mem.splitSequence(u8, inside, ", ");
        while (parts.next()) |word| : (count += 1) {
            if (count == method[1] or !isName(word)) return null;
            words[count] = word;
        }
        if (count != method[1]) return null;
        return .{
            .before = before,
            .sampler = words[0],
            .at = words[1],
            .bias = if (count == 3) words[2] else null,
            .after = after,
        };
    }
    return null;
}

fn explicitSample(arena: Allocator, call: Call) ![]const u8 {
    const scale: []const u8 = if (call.bias) |b| try arena.print(" * exp2({s})", .{b}) else "";
    return arena.print(
        "{0s}.SampleGrad({1s}, {2s}, {2s}_across{3s}, {2s}_down{3s}){4s}",
        .{ call.before, call.sampler, call.at, scale, call.after },
    );
}

fn boundLoops(arena: Allocator, source: []const u8) ![]const u8 {
    const lines = try split(arena, source);
    var open: usize = 0;
    for (lines, 0..) |line, at| {
        if (std.mem.eql(u8, line, "{")) open = at;
        const word = std.mem.trimStart(u8, line, " ");
        const limit = loopLimit(word) orelse continue;
        const indent = line[0 .. line.len - word.len];
        if (!derives(lines[at + 1 ..], indent)) continue;
        const most = largest(lines[open..at], limit) orelse continue;
        lines[at] = try arena.print("{s}[unroll({d})]\n{s}", .{ indent, most, line });
    }
    return std.mem.join(arena, "\n", lines);
}

fn loopLimit(line: []const u8) ?[]const u8 {
    const header = std.mem.cutPrefix(u8, line, "for (") orelse return null;
    const first, const rest = std.mem.cut(u8, header, "; ") orelse return null;
    if (!std.mem.endsWith(u8, std.mem.trimEnd(u8, first, "u"), " = 0")) return null;
    const condition, _ = std.mem.cut(u8, rest, "; ") orelse return null;
    _, const limit = std.mem.cut(u8, condition, " < ") orelse return null;
    return if (isName(limit)) limit else null;
}

fn derives(lines: []const []const u8, indent: []const u8) bool {
    for (lines) |line| {
        if (closes(line, indent)) return false;
        for (derivatives) |name| if (std.mem.find(u8, line, name) != null) return true;
    }
    return false;
}

fn largest(lines: []const []const u8, name: []const u8) ?u32 {
    var found: ?u32 = null;
    for (lines) |line| {
        const word = std.mem.trimStart(u8, line, " ");
        if (leads(word, name)) return null;
        const rest = std.mem.cutPrefix(u8, word, "int ") orelse
            std.mem.cutPrefix(u8, word, "uint ") orelse continue;
        if (!leads(rest, name)) continue;
        _, const choice = std.mem.cutLast(u8, rest, " ? ") orelse return null;
        const pair = std.mem.trimEnd(u8, choice, ";");
        const a, const b = std.mem.cut(u8, pair, " : ") orelse return null;
        found = @max(literal(a) orelse return null, literal(b) orelse return null);
    }
    return found;
}

fn literal(text: []const u8) ?u32 {
    return std.fmt.parseInt(u32, std.mem.trimEnd(u8, text, "u"), 10) catch null;
}

fn positionFirst(arena: Allocator, source: []const u8, stage: program.Stage) Failure![]const u8 {
    const title = switch (stage) {
        .vertex => "struct SPIRV_Cross_Output",
        .fragment => "struct SPIRV_Cross_Input",
    };
    const lines = try split(arena, source);
    const start = for (lines, 0..) |line, at| {
        if (std.mem.eql(u8, line, title)) break at + 2;
    } else return source;
    const end = try blockEnd(lines, start);
    for (lines[start..end], start..) |line, at| {
        if (!std.mem.endsWith(u8, line, " : SV_Position;")) continue;
        @memmove(lines[start + 1 .. at + 1], lines[start..at]);
        lines[start] = line;
        return std.mem.join(arena, "\n", lines);
    }
    if (stage == .vertex) return error.NoPosition;
    lines[start - 1] = "{\n    float4 spv_position : SV_Position;";
    return std.mem.join(arena, "\n", lines);
}

fn countNames(arena: Allocator, source: []const u8) !Names {
    var names: Names = .empty;
    var at: usize = 0;
    while (at < source.len) {
        const start = at;
        while (at < source.len and inName(source[at])) at += 1;
        const word = source[start..at];
        if (word.len == 0) at += 1;
        if (!isName(word)) continue;
        const entry = try names.getOrPutValue(arena, word, 0);
        entry.value_ptr.* += 1;
    }
    return names;
}

fn split(arena: Allocator, text: []const u8) ![][]const u8 {
    const lines = try arena.alloc([]const u8, std.mem.countScalar(u8, text, '\n') + 1);
    var parts = std.mem.splitScalar(u8, text, '\n');
    for (lines) |*line| line.* = parts.next().?;
    return lines;
}

fn closes(line: []const u8, indent: []const u8) bool {
    if (line.len != indent.len + 1 or line[indent.len] != '}') return false;
    return std.mem.startsWith(u8, line, indent);
}

fn findName(text: []const u8, from: usize, name: []const u8) ?usize {
    var at = from;
    while (std.mem.findPos(u8, text, at, name)) |start| : (at = start + 1) {
        if (start != 0 and inName(text[start - 1])) continue;
        if (leads(text[start..], name)) return start;
    }
    return null;
}

fn leads(text: []const u8, name: []const u8) bool {
    if (!std.mem.startsWith(u8, text, name)) return false;
    return text.len == name.len or !inName(text[name.len]);
}

fn isName(text: []const u8) bool {
    if (text.len == 0 or std.ascii.isDigit(text[0])) return false;
    for (text) |c| if (!inName(c)) return false;
    return true;
}

fn inName(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn expectRewrite(
    source: []const u8,
    places: Places,
    stage: program.Stage,
    wanted: Rewritten,
) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const made = try rewrite(arena.allocator(), source, places, stage);
    try std.testing.expectEqualStrings(wanted.text, made.text);
    try std.testing.expectEqualDeep(wanted.shape, made.shape);
}

test "registers follow the set and the binding, and unused resources go" {
    const source =
        \\ByteAddressBuffer _74 : register(t1);
        \\ByteAddressBuffer rest : register(t2);
        \\cbuffer Frame : register(b0)
        \\{
        \\    row_major float4x4 frame_view[2] : packoffset(c0);
        \\};
        \\cbuffer Idle : register(b1)
        \\{
        \\    float4 idle_tone : packoffset(c0);
        \\};
        \\cbuffer Push
        \\{
        \\    float4 _9_tone : packoffset(c0);
        \\};
        \\Texture2D<float4> near_map : register(t1);
        \\SamplerState _near_map_sampler : register(s1);
        \\Texture2D<float4> far_map : register(t0);
        \\SamplerComparisonState _far_map_sampler : register(s0);
        \\Texture2D<float4> spare_map : register(t3);
        \\SamplerState _spare_map_sampler : register(s3);
        \\float4 shade(float2 at)
        \\{
        \\    float far = far_map.SampleCmp(_far_map_sampler, at, 0.5f);
        \\    float4 near = near_map.Load(int3(at, 0)) * asfloat(_74.Load(0));
        \\    return mul(near * far * _9_tone, frame_view[1]);
        \\}
    ;
    const wanted =
        \\ByteAddressBuffer _74 : register(t2);
        \\
        \\cbuffer Frame : register(b0)
        \\{
        \\    row_major float4x4 frame_view[2] : packoffset(c0);
        \\};
        \\
        \\
        \\
        \\
        \\cbuffer Push : register(b13)
        \\{
        \\    float4 _9_tone : packoffset(c0);
        \\};
        \\Texture2D<float4> near_map : register(t0);
        \\
        \\Texture2D<float4> far_map : register(t1);
        \\SamplerComparisonState _far_map_sampler : register(s0);
        \\
        \\
        \\float4 shade(float2 at)
        \\{
        \\    float far = far_map.SampleCmp(_far_map_sampler, at, 0.5f);
        \\    float4 near = near_map.Load(int3(at, 0)) * asfloat(_74.Load(0));
        \\    return mul(near * far * _9_tone, frame_view[1]);
        \\}
    ;
    const places: Places = .{
        .textures = &.{ .{ .binding = 1 }, .{ .set = 1, .binding = 0 }, .{ .binding = 3 } },
        .bytes = &.{ .{ .set = 1, .binding = 1 }, .{ .set = 1, .binding = 2 } },
        .constants = &.{ .{}, .{ .binding = 1 } },
    };
    const bindings = [_]program.Binding{
        .{ .class = .constants, .set = 0, .binding = 0, .count = 1, .register = 0 },
        .{ .class = .texture, .set = 0, .binding = 1, .count = 1, .register = 0 },
        .{ .class = .texture, .set = 1, .binding = 0, .count = 1, .register = 1 },
        .{ .class = .sampler, .set = 1, .binding = 0, .count = 1, .register = 0 },
        .{ .class = .bytes, .set = 1, .binding = 1, .count = 1, .register = 2 },
    };
    const shape: program.Shape = .{ .bindings = &bindings, .push = push_register };
    try expectRewrite(source, places, .fragment, .{ .text = wanted, .shape = shape });
}

test "an array of textures has one sampler and takes its gradients before the switch" {
    const source =
        \\Texture2DArray<float4> m[64] : register(t5);
        \\SamplerState _m_sampler[64] : register(s5);
        \\float4 fetch(uint n, float3 p, float b)
        \\{
        \\    switch (int(n))
        \\    {
        \\        case 0: c = m[0].Sample(_m_sampler[0], p);
        \\        case 1: c = m[1].SampleBias(_m_sampler[1], p, b);
        \\    }
        \\    return m[2].Sample(_m_sampler[words[2]], p);
        \\}
    ;
    const wanted =
        \\Texture2DArray<float4> m[64] : register(t0);
        \\SamplerState _m_sampler : register(s0);
        \\float4 fetch(uint n, float3 p, float b)
        \\{
        \\    float2 p_across = ddx(p.xy);
        \\    float2 p_down = ddy(p.xy);
        \\    [forcecase]
        \\    switch (int(n))
        \\    {
        \\        case 0: c = m[0].SampleGrad(_m_sampler, p, p_across, p_down);
        \\        case 1: c = m[1].SampleGrad(_m_sampler, p, p_across * exp2(b), p_down * exp2(b));
        \\    }
        \\    return m[2].Sample(_m_sampler, p);
        \\}
    ;
    const bindings = [_]program.Binding{
        .{ .class = .texture, .set = 0, .binding = 5, .count = 64, .register = 0 },
        .{ .class = .sampler, .set = 0, .binding = 5, .count = 1, .register = 0 },
    };
    const places: Places = .{ .textures = &.{.{ .binding = 5 }} };
    const shape: program.Shape = .{ .bindings = &bindings };
    try expectRewrite(source, places, .fragment, .{ .text = wanted, .shape = shape });
}

test "a loop that takes derivatives gets its largest count, other loops stay" {
    const source =
        \\float faded(float2 at)
        \\{
        \\    int taps = (at.x > 1.5f) ? 4 : 1;
        \\    int turns = (at.x > 1.5f) ? 9 : 1;
        \\    float sum = 0.0f;
        \\    for (int i = 0; i < taps; i++)
        \\    {
        \\        sum += fwidth(at.x);
        \\    }
        \\    for (int i = 0; i < turns; i++)
        \\    {
        \\        sum += at.y;
        \\    }
        \\    return sum;
        \\}
    ;
    const loop = "    for (int i = 0; i < taps; i++)";
    const before, const after = std.mem.cut(u8, source, loop).?;
    const gpa = std.testing.allocator;
    const wanted = try gpa.print("{s}    [unroll(4)]\n{s}{s}", .{ before, loop, after });
    defer gpa.free(wanted);
    try expectRewrite(source, .{}, .fragment, .{ .text = wanted, .shape = .{} });
}

test "the position comes first between the stages; the base constants get a register" {
    const vertex =
        \\cbuffer SPIRV_Cross_VertexInfo
        \\{
        \\    int SPIRV_Cross_BaseVertex;
        \\    int SPIRV_Cross_BaseInstance;
        \\};
        \\struct SPIRV_Cross_Output
        \\{
        \\    float2 uv : TEXCOORD0;
        \\    float3 way : TEXCOORD1;
        \\    precise float4 gl_Position : SV_Position;
        \\};
        \\int first() { return SPIRV_Cross_BaseInstance; }
    ;
    const vertex_wanted =
        \\cbuffer SPIRV_Cross_VertexInfo : register(b12)
        \\{
        \\    int SPIRV_Cross_BaseVertex;
        \\    int SPIRV_Cross_BaseInstance;
        \\};
        \\struct SPIRV_Cross_Output
        \\{
        \\    precise float4 gl_Position : SV_Position;
        \\    float2 uv : TEXCOORD0;
        \\    float3 way : TEXCOORD1;
        \\};
        \\int first() { return SPIRV_Cross_BaseInstance; }
    ;
    const placed: Rewritten = .{ .text = vertex_wanted, .shape = .{ .base = base_register } };
    try expectRewrite(vertex, .{}, .vertex, placed);
    const title = "struct SPIRV_Cross_Input\n{\n";
    const members = "    float2 uv : TEXCOORD0;\n};";
    const added = title ++ "    float4 spv_position : SV_Position;\n" ++ members;
    try expectRewrite(title ++ members, .{}, .fragment, .{ .text = added, .shape = .{} });
}

test "constant 0 makes four variants, another constant fails" {
    const source = "static const int first_pass = SPIRV_CROSS_CONSTANT_ID_0;";
    try expectRewrite(source, .{}, .fragment, .{ .text = source, .shape = .{ .variants = 4 } });
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const other = "static const int first_pass = SPIRV_CROSS_CONSTANT_ID_1;";
    const made = rewrite(arena.allocator(), other, .{}, .fragment);
    try std.testing.expectError(error.UnknownConstant, made);
}

test "a program that samples 17 textures or names an unknown resource fails" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const keep = arena.allocator();
    var text: std.Io.Writer.Allocating = .init(keep);
    var places: [17]Place = undefined;
    for (&places, 0..) |*place, n| {
        place.* = .{ .binding = @intCast(n) };
        const lines = "Texture2D<float4> m{0d} : register(t{0d});\n" ++
            "SamplerState _m{0d}_sampler : register(s{0d});\n" ++
            "static float4 c{0d} = m{0d}.Sample(_m{0d}_sampler, 0.0f.xx);\n";
        try text.writer.print(lines, .{n});
    }
    const crowded = rewrite(keep, text.written(), .{ .textures = &places }, .fragment);
    try std.testing.expectError(error.TooManyRegisters, crowded);
    const image = "RWTexture2D<float4> page : register(u0);";
    const unknown = rewrite(keep, image, .{}, .fragment);
    try std.testing.expectError(error.UnknownResource, unknown);
}
