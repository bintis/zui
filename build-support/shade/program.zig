// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
pub const list_name = "list.zon";
pub const constant = "SPIRV_CROSS_CONSTANT_ID_0";
pub const covers = 4;

pub const Stage = enum(u8) { vertex, fragment };
pub const Class = enum(u8) { texture, sampler, constants, bytes };
pub const Binding = struct { class: Class, set: u8, binding: u8, count: u8, register: u8 };

pub const Shape = struct {
    bindings: []const Binding = &.{},
    push: ?u8 = null,
    base: ?u8 = null,
    variants: u8 = 1,
};

pub const Program = struct { name: []const u8, stage: Stage, source: u64, shape: Shape };
