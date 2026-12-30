// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const Sha256 = std.crypto.hash.sha2.Sha256;
const Str = []const u8;

fn check(comptime name: Str) !void {
    const source = @embedFile("shaders/" ++ name);
    var digest: [32]u8 = undefined;
    Sha256.hash(source, &digest, .{});
    const key = std.fmt.bytesToHex(digest, .lower);
    const manifest = @embedFile("shaders/shaders.sha256");
    var lines = std.mem.tokenizeAny(u8, manifest, "\r\n");
    while (lines.next()) |line| {
        if (!std.mem.endsWith(u8, line, "  " ++ name)) continue;
        return std.testing.expectEqualStrings(&key, line[0 .. line.len - name.len - 2]);
    }
    return error.MissingSource;
}

test "the offline shader manifest covers all sources and both compiled formats" {
    inline for (.{ "shape.glsl", "zui.glsl" }) |path| try check(path);
    try check("zui.frag.d3d.spv");
    try check("zui.vert.d3d.spv");
    const stages = .{
        "zui.vert",  "zui.frag",  "filter.vert", "filter.frag", "glass.frag",
        "blit.vert", "blit.frag",
    };
    inline for (stages) |name| {
        const bytes = @embedFile("shaders/" ++ name ++ ".dxbc");
        try std.testing.expectEqualStrings("DXBC", bytes[0..4]);
        try check(name);
        try check(name ++ ".spv");
        try check(name ++ ".dxbc");
    }
}
