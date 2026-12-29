// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
#version 450
#extension GL_GOOGLE_include_directive : require
#include "zui.glsl"
#include "shape.glsl"

layout(location = 0) in vec2 local;
layout(location = 1) flat in uint index;
layout(location = 2) flat in float alpha;
layout(location = 3) in vec2 clip_point[4];
layout(location = 7) flat in vec4 swing;
#ifdef ZUI_SIMPLE_BOX
layout(location = 8) flat in vec4 solid;
layout(location = 9) flat in vec4 bounds;
layout(location = 10) flat in uint packed_fill;
#endif
layout(location = 0) out vec4 result;

float erf(float x) {
    float t = 1.0 / (1.0 + 0.3275911 * abs(x));
    float poly = ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t
        + 0.254829592) * t;
    return sign(x) * (1.0 - poly * exp(-x * x));
}

vec4 premultiply(vec4 c) {
    return vec4(c.rgb * c.a, c.a);
}

#define PICKS \
    PICK(0) PICK(1) PICK(2) PICK(3) PICK(4) PICK(5) PICK(6) PICK(7) \
    PICK(8) PICK(9) PICK(10) PICK(11) PICK(12) PICK(13) PICK(14) PICK(15) \
    PICK(16) PICK(17) PICK(18) PICK(19) PICK(20) PICK(21) PICK(22) PICK(23) \
    PICK(24) PICK(25) PICK(26) PICK(27) PICK(28) PICK(29) PICK(30) PICK(31) \
    PICK(32) PICK(33) PICK(34) PICK(35) PICK(36) PICK(37) PICK(38) PICK(39) \
    PICK(40) PICK(41) PICK(42) PICK(43) PICK(44) PICK(45) PICK(46) PICK(47) \
    PICK(48) PICK(49) PICK(50) PICK(51) PICK(52) PICK(53) PICK(54) PICK(55) \
    PICK(56) PICK(57) PICK(58) PICK(59) PICK(60) PICK(61) PICK(62) PICK(63)

#define PICK(i) case i: return texture(arrays[i], at);
vec4 fetch(uint texture_index, vec3 at) {
    switch (int(texture_index)) { PICKS }
    return vec4(0.0);
}

#undef PICK
#define PICK(i) case i: return texture(arrays[i], at, bias);
vec4 fetchFine(uint texture_index, vec3 at, float bias) {
    switch (int(texture_index)) { PICKS }
    return vec4(0.0);
}

vec4 stopColor(uint g, uint i) {
    return unpackUnorm4x8(gradient_words[g + 2u + i / 4u][i % 4u]);
}

float stopPosition(uint g, uint i) {
    return uintBitsToFloat(gradient_words[g + 4u + i / 4u][i % 4u]);
}

vec4 paint(Instance o, vec2 size) {
    if ((o.flags & flag_gradient) == 0u) return premultiply(unpackUnorm4x8(o.fill));
    uint g = (gradient_base + o.fill) * 6u;
    uvec4 head = gradient_words[g];
    vec4 params = uintBitsToFloat(gradient_words[g + 1u]);
    float t;
    if (head.x == 0u) {
        float reach = abs(size.x * params.x) + abs(size.y * params.y);
        t = dot(local - size * 0.5, params.xy) / max(reach, 0.000001) + 0.5;
    } else {
        t = length((local / size - params.xy) / max(abs(params.zw), vec2(0.000001)));
    }
    vec4 color = stopColor(g, 0u);
    for (uint i = 1u; i < head.y; i++) {
        float before = stopPosition(g, i - 1u);
        float after = stopPosition(g, i);
        if (t <= before) break;
        float part = clamp((t - before) / max(after - before, 0.000001), 0.0, 1.0);
        color = mix(stopColor(g, i - 1u), stopColor(g, i), part);
    }
    return premultiply(color);
}

vec4 toned(Instance o, vec4 color) {
    float light = dot(color.rgb, vec3(0.2126, 0.7152, 0.0722));
    vec2 tone = o.tone * swing.xy;
    color.rgb = clamp(mix(vec3(light), color.rgb, tone.x) * tone.y, vec3(0.0), vec3(color.a));
    return color;
}

float within(vec2 p, vec2 half_size, vec4 radii, float down) {
    float d = rounded(p, half_size, radii);
    float kept = float(all(lessThan(abs(p) - half_size, 0.49 / down * fwidth(p))));
    return kept * clamp(0.5 - d * down / max(fwidth(d), 0.0001), 0.0, 1.0);
}

vec4 faded(Instance o, vec2 size) {
    vec2 grain = fwidth(local);
    float down = max(1.0, grain.x * scale * swing.z);
    int taps = down > 1.5 ? 4 : 1;
    vec4 sum = vec4(0.0);
    for (int i = 0; i < taps; i++) {
        vec2 side = taps == 1 ? vec2(0.0) : (vec2(i & 1, i >> 1) - 0.5) / down;
        vec2 at = local + side * grain;
        float part = within(at - size * 0.5, size * 0.5, o.radii, down);
        uint clip = o.clip;
        for (int k = 0; k < 4 && clip != none; k++) {
            vec4 rect = uintBitsToFloat(clip_words[(clip_base + clip) * 2u]);
            uvec2 record = clipRecord(clip);
            vec2 p = clip_point[k] + side * fwidth(clip_point[k]) - rect.xy - rect.zw * 0.5;
            part *= within(p, rect.zw * 0.5, vec4(uintBitsToFloat(record.x)), down);
            clip = record.y >> 16;
        }
        vec2 uv = mix(o.source.xy, o.source.zw, clamp(at / size, 0.0, 1.0));
        vec3 spot = vec3(uv, float(o.layer));
        sum += toned(o, fetchFine(o.texture_index, spot, -log2(down)) * part);
    }
    vec4 width = vec4(unpackHalf2x16(o.fill), unpackHalf2x16(o.edge_color));
    vec4 d = vec4(local, size - local).yzwx * swing.wzwz;
    vec4 a = smoothstep(vec4(0.0), max(width, vec4(0.000001)), d);
    return sum / float(taps) * (a.x * a.y * a.z * a.w);
}

#ifdef ZUI_LINEAR_INTERIOR
vec4 interior() {
    vec2 size = paint_span.xy;
    vec2 axis = paint_span.zw;
    float reach = abs(size.x * axis.x) + abs(size.y * axis.y);
    float t = dot(local - size * 0.5, axis) / max(reach, 0.000001) + 0.5;
    if (t <= stop_points.x) return unpackUnorm4x8(stop_colors.x);
    uint lo = 0u;
    if (stop_count > 2u && t > stop_points.y) {
        lo = stop_count > 3u && t > stop_points.z ? 2u : 1u;
    }
    float a = stop_points[lo];
    float b = stop_points[lo + 1u];
    float part = clamp((t - a) / max(b - a, 0.000001), 0.0, 1.0);
    return mix(unpackUnorm4x8(stop_colors[lo]), unpackUnorm4x8(stop_colors[lo + 1u]), part);
}
#endif

void main() {
#ifdef ZUI_LINEAR_INTERIOR
    if (stop_count != 0u && index == instance_base) {
        vec4 c = interior();
        if (draw_border != 0u) {
            vec2 half_size = paint_span.xy * 0.5;
            vec2 center = local - half_size;
            float d = rounded(center, half_size, box_radii);
            float in_box = float(all(lessThan(abs(center) - half_size, 0.49 * fwidth(local))));
            float full = cover(d) * in_box;
            float inner = border_width > 0.0 ? cover(d + border_width) * in_box : full;
            c = c * inner + premultiply(unpackUnorm4x8(border_color)) * (full - inner);
        }
        Instance box;
        box.tone = vec2(1.0);
        result = toned(box, c) * alpha;
        return;
    }
#endif
#ifdef ZUI_SIMPLE_BOX
    if (solid.x > 0.0) {
        vec2 half_size = solid.xy * 0.5;
        vec2 center = local - half_size;
        float kept = float(all(lessThan(abs(center) - half_size, 0.49 * fwidth(local))));
        float full = kept * cover(rounded(center, half_size, vec4(solid.z)));
        vec4 c = premultiply(unpackUnorm4x8(packed_fill)) * full;
        if (solid.w >= 0.0) {
            vec2 half_clip = bounds.zw * 0.5;
            vec2 p = clip_point[0] - bounds.xy - half_clip;
            kept = float(all(lessThan(abs(p) - half_clip, 0.49 * fwidth(p))));
            c *= kept * cover(rounded(p, half_clip, vec4(solid.w)));
        }
        Instance box;
        box.tone = vec2(1.0);
        result = toned(box, c) * alpha;
        return;
    }
#endif
    Instance o = instance(index);
    vec2 size = o.rect.zw;
    if ((o.flags & flag_faded) != 0u) {
        result = faded(o, size) * alpha;
        return;
    }
    vec2 center = local - size * 0.5;
    float d = rounded(center, size * 0.5, o.radii);
    float inside = float(all(lessThan(abs(center) - size * 0.5, 0.49 * fwidth(local))));
    vec4 color;
    if (o.kind == kind_box) {
        float full = cover(d) * inside;
        float inner = o.edge_width > 0.0 ? cover(d + o.edge_width) * inside : full;
        color = paint(o, size) * inner + premultiply(unpackUnorm4x8(o.edge_color)) * (full - inner);
    } else if (o.kind == kind_shadow) {
        float spread = 0.5 - 0.5 * erf(d / (max(o.soft * 0.5, 0.0001) * 1.4142136));
        color = premultiply(unpackUnorm4x8(o.fill)) * spread;
    } else {
        vec2 uv = mix(o.source.xy, o.source.zw, clamp(local / size, 0.0, 1.0));
        vec4 texel = fetch(o.texture_index, vec3(uv, float(o.layer)));
        if (o.kind == kind_mask) {
            vec2 held = step(vec2(0.0), local) * step(local, size);
            bool colored = (o.flags & flag_colored) != 0u;
            vec4 tint = colored ? texel * unpackUnorm4x8(o.fill).a : paint(o, size) * texel.r;
            color = tint * held.x * held.y;
        } else {
            color = texel * cover(d) * inside;
        }
    }
    uint clip = o.clip;
    for (int k = 0; k < 4 && clip != none; k++) {
        vec4 rect = uintBitsToFloat(clip_words[(clip_base + clip) * 2u]);
        uvec2 record = clipRecord(clip);
        vec2 half_size = rect.zw * 0.5;
        vec2 p = clip_point[k] - rect.xy - half_size;
        float kept = float(all(lessThan(abs(p) - half_size, 0.49 * fwidth(p))));
        color *= kept * cover(rounded(p, half_size, vec4(uintBitsToFloat(record.x))));
        clip = record.y >> 16;
    }
    result = toned(o, color) * alpha;
}
