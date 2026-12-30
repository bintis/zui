// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Io = std.Io;
const Str = []const u8;
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const cwd = Io.Dir.cwd;

const names = [_]Str{
    "zui.vert",  "zui.frag",  "filter.vert", "filter.frag", "glass.frag",
    "blit.vert", "blit.frag",
};

fn contains(text: Str, key: Str) bool {
    return std.mem.find(u8, text, key) != null;
}

fn require(text: Str, keys: []const Str) !void {
    for (keys) |key| {
        if (!contains(text, key)) {
            if (!@import("builtin").is_test) std.log.err("missing binding {s}", .{key});
            return error.InvalidBinding;
        }
    }
}

fn fine(alloc: Allocator, source: Str) !Str {
    const expr = "(abs(ddx_fine(d)) + abs(ddy_fine(d)))";
    try require(source, &.{"fwidth(d)"});
    return std.mem.replaceOwned(u8, alloc, source, "fwidth(d)", expr);
}

fn adjust(alloc: Allocator, shader: Str, source: Str) !Str {
    if (std.mem.eql(u8, shader, "filter.frag")) {
        const input = "    float4 gl_FragCoord : SV_Position;";
        try require(source, &.{input});
        const linked = "    float2 uv : TEXCOORD0;\n" ++ input;
        const bound = try std.mem.replaceOwned(u8, alloc, source, input, linked);
        defer alloc.free(bound);
        const sum = "float4 sum =";
        const add = "sum += (pick(param) * w);";
        const output = "static float4 result;";
        try require(bound, &.{ sum, add, output });
        const strict = try std.mem.replaceOwned(u8, alloc, bound, sum, "precise " ++ sum);
        defer alloc.free(strict);
        const fused = "sum = mad(pick(param), w.xxxx, sum);";
        const ordered = try std.mem.replaceOwned(u8, alloc, strict, add, fused);
        defer alloc.free(ordered);
        const target = "static precise float4 result;";
        const exact = try std.mem.replaceOwned(u8, alloc, ordered, output, target);
        defer alloc.free(exact);
        return fine(alloc, exact);
    }
    if (std.mem.endsWith(u8, shader, ".vert")) {
        try require(source, &.{"gl_Position.y = -gl_Position.y;"});
    }
    if (std.mem.eql(u8, shader, "glass.frag")) return fine(alloc, source);
    if (!std.mem.eql(u8, shader, "zui.frag")) return source;
    const declaration = "SamplerState _arrays_sampler[64] : register(s5);";
    try require(source, &.{ declaration, "arrays[64] : register(t5);" });
    const shared = "SamplerState _arrays_sampler : register(s0);";
    var out = try std.mem.replaceOwned(u8, alloc, source, declaration, shared);
    defer alloc.free(out);
    for (0..64) |slot| {
        var scratch: [64]u8 = undefined;
        const name = try std.fmt.bufPrint(&scratch, "_arrays_sampler[{d}]", .{slot});
        try require(out, &.{name});
        const replacement = try std.mem.replaceOwned(u8, alloc, out, name, "_arrays_sampler");
        alloc.free(out);
        out = replacement;
    }
    if (contains(out, "_arrays_sampler[")) return error.ExtraSampler;
    return fine(alloc, out);
}

fn inspect(shader: Str, assembly: Str) !void {
    if (std.mem.eql(u8, shader, "blit.vert")) {
        return require(assembly, &.{
            "CB0[8]", "vertex_id", "instance_id", "dcl_output_siv o0.xyzw, position",
        });
    }
    if (std.mem.eql(u8, shader, "blit.frag")) {
        return require(assembly, &.{
            "v0.xy, position", "ld_indexable(texture2d)", "t0.xyzw", "dcl_output o0.xyzw",
        });
    }
    if (std.mem.endsWith(u8, shader, ".frag")) {
        try require(assembly, &.{ "deriv_rtx_fine", "deriv_rty_fine" });
    }
    if (std.mem.eql(u8, shader, "zui.vert")) {
        try require(assembly, &.{
            "CB0[3]",              "dcl_resource_raw t0", "dcl_resource_raw t1",
            "dcl_resource_raw t2", "dcl_resource_raw t4", "dcl_output o1.z",
            "dcl_output o7.xyzw",  "dcl_output o8.xyzw",  "dcl_output_siv o9.xyzw, position",
        });
    } else if (std.mem.eql(u8, shader, "zui.frag")) {
        try require(assembly, &.{
            "CB0[8]",
            "dcl_input_ps constant v1.z",
            "dcl_input_ps constant v7.xyzw",
            "dcl_input_ps constant v8.xyzw",
            "dcl_resource_raw t0",
            "dcl_resource_raw t2",
            "dcl_resource_raw t3",
            "dcl_sampler s0, mode_default",
        });
        if (std.mem.count(u8, assembly, "dcl_sampler ") != 1) return error.ExtraSampler;
        for (5..69) |i| {
            var buf: [100]u8 = undefined;
            const fmt = "dcl_resource_texture2darray (float,float,float,float) t{d}";
            const item = try std.fmt.bufPrint(&buf, fmt, .{i});
            const at = std.mem.find(u8, assembly, item) orelse return error.MissingTexture;
            const end = at + item.len;
            if (end < assembly.len and std.ascii.isDigit(assembly[end])) {
                return error.TextureSlotMismatch;
            }
        }
        if (std.mem.count(u8, assembly, "dcl_resource_texture2darray ") != 64) {
            return error.TextureSlots;
        }
    } else if (std.mem.eql(u8, shader, "glass.frag")) {
        try require(assembly, &.{
            "CB0[2]",         "dcl_resource_raw t2", "dcl_input_ps linear v0.xy",
            "dcl_sampler s0", "dcl_sampler s1",
        });
    } else if (std.mem.eql(u8, shader, "filter.vert")) {
        try require(assembly, &.{ "CB0[1]", "dcl_output_siv o1.xyzw, position" });
    } else if (std.mem.eql(u8, shader, "filter.frag")) {
        try require(assembly, &.{
            "CB0[8]",
            "dcl_input_ps_siv linear noperspective v1.xy, position",
            "mad [precise]",
            "mul [precise] o0.xyzw",
        });
    } else return error.UnknownStage;
}

const Run = struct {
    io: Io,
    allocator: Allocator,
    cross: Str,
    compiler: Str,
    root: Str,
    out: Str,
    manifest: Io.File,

    fn execute(r: Run, argv: []const Str) !void {
        const result = try std.process.run(r.allocator, r.io, .{
            .argv = argv,
            .create_no_window = true,
        });
        defer r.allocator.free(result.stdout);
        defer r.allocator.free(result.stderr);
        try Io.File.stderr().writeStreamingAll(r.io, result.stderr);
        try Io.File.stderr().writeStreamingAll(r.io, result.stdout);
        if (result.term != .exited or result.term.exited != 0) return error.CompilerFailed;
    }

    fn path(r: Run, dir: Str, name: Str, suffix: Str) !Str {
        return std.fmt.allocPrint(r.allocator, "{s}/{s}{s}", .{ dir, name, suffix });
    }

    fn read(r: Run, file: Str) !Str {
        return cwd().readFileAlloc(r.io, file, r.allocator, .limited(64 << 20));
    }

    fn record(r: Run, file: Str, label: Str) !void {
        const data = try r.read(file);
        defer r.allocator.free(data);
        var hash: [32]u8 = undefined;
        Sha256.hash(data, &hash, .{});
        var buf: [512]u8 = undefined;
        const row = try std.fmt.bufPrint(&buf, "{s}  {s}\n", .{
            std.fmt.bytesToHex(hash, .lower), label,
        });
        try r.manifest.writeStreamingAll(r.io, row);
    }

    fn stage(r: Run, name: Str) !void {
        const vertex = std.mem.endsWith(u8, name, ".vert");
        const spv = try r.path(r.root, name, ".spv");
        const dx = std.mem.startsWith(u8, name, "zui.");
        const input = if (dx) try r.path(r.root, name, ".d3d.spv") else spv;
        const hlsl = try r.path(r.out, name, ".hlsl");
        const dxbc = try r.path(r.out, name, ".dxbc");
        const listing = try r.path(r.out, name, ".asm");
        const args = [_]Str{
            r.cross, input, "--hlsl", "--shader-model", "50", "--output", hlsl, "--flip-vert-y",
        };
        try r.execute(args[0 .. args.len - @as(usize, @intFromBool(!vertex))]);
        const text = try adjust(r.allocator, name, try r.read(hlsl));
        try cwd().writeFile(r.io, .{ .sub_path = hlsl, .data = text });
        const profile = if (vertex) "vs_5_0" else "ps_5_0";
        try r.execute(&.{
            r.compiler, "/nologo", "/T",  profile, "/O3", "/E", "main",
            "/Fo",      dxbc,      "/Fc", listing, hlsl,
        });
        if (!std.mem.startsWith(u8, try r.read(dxbc), "DXBC")) return error.InvalidFile;
        try inspect(name, try r.read(listing));
        try r.record(try r.path(r.root, name, ""), name);
        try r.record(spv, std.fs.path.basename(spv));
        if (dx) try r.record(input, std.fs.path.basename(input));
        try r.record(dxbc, std.fs.path.basename(dxbc));
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(arena);
    if (argv.len != 5) return error.ExpectedCrossFxcSourceOutput;
    const io = init.io;
    try cwd().createDirPath(io, argv[4]);
    const name = try std.fmt.allocPrint(arena, "{s}/shaders.sha256", .{argv[4]});
    const file = try cwd().createFile(io, name, .{});
    defer file.close(io);
    const owner = "// Copyright (c) 2026 Bintis@Xiryn\n// SPDX-License-Identifier: MIT\n";
    try file.writeStreamingAll(io, owner);
    const r = Run{
        .io = io,
        .allocator = arena,
        .cross = argv[1],
        .compiler = argv[2],
        .root = argv[3],
        .out = argv[4],
        .manifest = file,
    };
    try r.record(r.cross, "spirv-cross.exe");
    try r.record(r.compiler, "fxc.exe");
    for ([_]Str{ "shape.glsl", "zui.glsl" }) |src| {
        try r.record(try r.path(r.root, src, ""), src);
    }
    for (names) |stage| try r.stage(stage);
}

test "filter and glass agree on the first interpolant" {
    const a = std.testing.allocator;
    const input = "    float4 gl_FragCoord : SV_Position;";
    const blend = "static float4 result; float4 sum = 0.0f.xxxx; sum += (pick(param) * w);";
    const text = try adjust(a, "filter.frag", input ++ "\nfwidth(d)\n" ++ blend);
    defer a.free(text);
    try std.testing.expect(contains(text, "TEXCOORD0;\n    float4 gl_FragCoord"));
    try std.testing.expect(contains(text, "abs(ddx_fine(d)) + abs(ddy_fine(d))"));
    try std.testing.expect(!contains(text, "fwidth(d)"));
    try std.testing.expect(contains(text, "static precise float4 result;"));
    try std.testing.expect(contains(text, "precise float4 sum ="));
    try std.testing.expect(contains(text, "sum = mad(pick(param), w.xxxx, sum);"));
    try std.testing.expectError(error.InvalidBinding, adjust(a, "filter.frag", input ++ blend));
    try std.testing.expectError(error.InvalidBinding, adjust(a, "filter.frag", input));
    try std.testing.expectError(error.InvalidBinding, adjust(a, "glass.frag", "fwidth(p)"));
    try std.testing.expectError(error.InvalidBinding, inspect("filter.vert", "CB0[1]"));
}
