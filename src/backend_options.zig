// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
const root = @import("root");
const native = @hasDecl(root, "zui_native_renderer") and root.zui_native_renderer;
pub const renderer = if (native) "native" else "vulkan";
pub const logic = false;
