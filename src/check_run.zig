// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;

pub fn run(init: std.process.Init.Minimal) !void {
    if (builtin.test_functions.len == 0) return error.NoTests;
    testing.environ = init.environ;
    for (builtin.test_functions) |entry| {
        testing.allocator_instance = .init(std.heap.page_allocator, .{});
        testing.io_instance = .init(testing.allocator, .{ .environ = init.environ });
        entry.func() catch |failure| {
            if (failure != error.SkipZigTest) {
                std.log.err("{s}: {t}", .{ entry.name, failure });
                return failure;
            }
        };
        testing.io_instance.deinit();
        if (testing.allocator_instance.deinit() != 0) return error.MemoryLeaked;
    }
}
