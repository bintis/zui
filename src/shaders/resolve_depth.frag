// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
#version 450
layout(set = 0, binding = 0) uniform sampler2DMS tex;
void main() {
    gl_FragDepth = texelFetch(tex, ivec2(gl_FragCoord.xy), 0).r;
}
