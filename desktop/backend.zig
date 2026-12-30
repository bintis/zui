// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const options = @import("backend_options.zig");

pub const Kind = enum { vulkan, d3d11, d3d12, ca };
pub const logic = options.logic;
pub const selected = if (builtin.is_test and std.mem.eql(u8, options.renderer, "test-ca"))
    Kind.ca
else
    select(builtin.target, options.renderer) orelse
        @compileError("The selected ZUI backend is unavailable for this target");

pub const renderer = switch (selected) {
    .vulkan, .d3d11, .d3d12 => @import("vulkan_backend.zig").renderer,
    .ca => @import("backends/ca/root.zig"),
};

fn select(target: std.Target, option: []const u8) ?Kind {
    const primary: Kind = switch (target.os.tag) {
        .windows => .d3d11,
        .macos => .ca,
        else => .vulkan,
    };
    if (std.mem.eql(u8, option, "native")) return primary;
    if (std.mem.eql(u8, option, "auto")) return .vulkan;
    const requested = std.meta.stringToEnum(Kind, option) orelse return null;
    const twelve = requested == .d3d12 and target.os.tag == .windows;
    return if (requested == .vulkan or requested == primary or twelve) requested else null;
}

test "auto preserves compatibility and the native override respects mobile ABIs" {
    var target = builtin.target;
    for ([_]std.Target.Os.Tag{ .windows, .macos, .ios, .linux }) |os| {
        target.os.tag = os;
        const native: Kind = switch (os) {
            .windows => .d3d11,
            .macos => .ca,
            else => .vulkan,
        };
        try std.testing.expectEqual(Kind.vulkan, select(target, "auto").?);
        try std.testing.expectEqual(native, select(target, "native").?);
        for (std.enums.values(Kind)) |kind| {
            const twelve = kind == .d3d12 and os == .windows;
            const valid = kind == .vulkan or kind == native or twelve;
            try std.testing.expectEqual(valid, select(target, @tagName(kind)) != null);
        }
    }
    target.abi = .android;
    try std.testing.expectEqual(Kind.vulkan, select(target, "native").?);
    try std.testing.expectEqual(null, select(target, "ca"));
    try std.testing.expectEqual(null, select(target, "d3d11"));
}
