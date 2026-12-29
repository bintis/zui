// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
#version 450
layout(push_constant) uniform Blit {
    vec4 source;
    float level;
    float layer;
};
layout(set = 0, binding = 0) uniform sampler2DArray tex;
layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 result;
void main() {
    result = textureLod(tex, vec3(source.xy + uv * source.zw, layer), level);
}
