// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
#version 450
layout(push_constant) uniform Batch {
    vec4 boxes[8];
};
void main() {
    vec4 box = boxes[gl_InstanceIndex];
    vec2 corner = vec2(gl_VertexIndex & 1, gl_VertexIndex >> 1);
    gl_Position = vec4(box.xy + corner * box.zw, 0.0, 1.0);
}
