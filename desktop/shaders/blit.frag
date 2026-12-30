// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
#version 450
layout(set = 0, binding = 0) uniform sampler2D canvas;
layout(location = 0) out vec4 result;
void main() {
    result = texelFetch(canvas, ivec2(gl_FragCoord.xy), 0);
}
