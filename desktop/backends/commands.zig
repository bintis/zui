// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const pipelines = @import("zui_core").pipelines;
pub const Push = pipelines.Push;
pub const Filter = pipelines.Filter;

const uploads = @import("zui_core").uploads;
pub const Record = uploads.Record;
pub const Pages = uploads.Pages;
pub const strides = uploads.strides;

test "GPU parameter offsets and the shared instance stride stay stable" {
    const std = @import("std");
    try std.testing.expectEqual(40, @offsetOf(Push, "instance_base"));
    try std.testing.expectEqual(112, @offsetOf(Filter, "grain"));
    try std.testing.expectEqual(44, @sizeOf(Push));
    try std.testing.expectEqual(116, @sizeOf(Filter));
    try std.testing.expectEqual(64, strides[@backingInt(Record.instances)]);
}
