// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const std = @import("std");
const nt = std.os.windows.ntdll;

pub const Library = struct {
    module: *anyopaque,

    pub fn open(comptime name: []const u8) !@This() {
        var library: @This() = undefined;
        const path = std.unicode.utf8ToUtf16LeStringLiteral(name);
        const status = nt.LdrLoadDll(null, null, &.init(path), &library.module);
        return if (status == .SUCCESS) library else error.FileNotFound;
    }

    pub fn close(self: *@This()) void {
        _ = nt.LdrUnloadDll(self.module);
    }

    pub fn lookup(self: *@This(), comptime T: type, name: [:0]const u8) ?T {
        var symbol: *anyopaque = undefined;
        const status = nt.LdrGetProcedureAddress(self.module, &.initZ(name), 0, &symbol);
        return if (status == .SUCCESS) @ptrCast(@alignCast(symbol)) else null;
    }
};
