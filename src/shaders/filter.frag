// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
#version 450
#extension GL_GOOGLE_include_directive : require
#include "shape.glsl"
layout(push_constant) uniform Filter {
    vec4 destination;
    vec4 edge_width;
    vec4 edge_box;
    vec4 spot;
    vec4 source;
    vec4 filter_value;
    vec4 blur;
    float grain;
};
layout(set = 0, binding = 0) uniform sampler2D tex;
layout(location = 0) out vec4 result;
#ifndef ZUI_WORLD
vec3 spread() {
    vec3 at = dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715)) + vec3(0.0, 0.4, 0.8);
    return fract(52.9829189 * fract(at)) - 0.5;
}
#endif
vec4 pick(vec2 at) {
    vec2 size = vec2(textureSize(tex, 0));
    vec2 texel = round(at * round(source.zw * size) * 256.0) + 0.25;
    return texture(tex, (texel / 256.0 + round(source.xy * size)) / size);
}
vec4 soft(vec2 at) {
    vec4 sum = vec4(0.0);
    float total = 0.0;
    for (int i = -12; i <= 12; i++) {
        float w = exp(-float(i * i) / 72.0);
        sum += pick(min(at + blur.xy * float(i), blur.zw)) * w;
        total += w;
    }
    return sum / total;
}

void main() {
    vec2 p = gl_FragCoord.xy - spot.xy;
    vec2 at = abs(p) * spot.zw;
    vec4 c = blur.x + blur.y > 0.0 ? soft(at) : pick(at);
#ifndef ZUI_WORLD
    c.rgb += spread() * grain;
#endif
    float l = dot(c.rgb, vec3(0.2126, 0.7152, 0.0722));
    c.rgb = clamp(mix(vec3(l), c.rgb, filter_value.x) * filter_value.y, vec3(0.0), vec3(c.a));
    vec2 low = p - edge_box.xy;
    vec2 high = edge_box.xy + edge_box.zw - p;
    vec4 d = vec4(low.y, high.x, high.y, low.x);
    vec4 width = max(edge_width, vec4(0.000001));
    vec4 a = smoothstep(vec4(0.0), width, d);
    vec2 half_size = edge_box.zw * 0.5;
    float r = cover(rounded(p - edge_box.xy - half_size, half_size, vec4(filter_value.w)));
    float corner = mix(1.0, r, step(0.000001, filter_value.w));
#ifdef ZUI_WORLD
    c *= filter_value.z * a.x * a.y * a.z * a.w * corner;
    result = dithered(c, grain > 0.0 ? p : gl_FragCoord.xy);
#else
    result = c * (filter_value.z * a.x * a.y * a.z * a.w * corner);
#endif
}