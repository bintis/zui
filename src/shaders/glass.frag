// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
#version 450
#extension GL_GOOGLE_include_directive : require
#include "shape.glsl"

struct GlassParams {
    vec4 layer_box;
    vec4 edge_box;
    vec4 tex_limit;
    vec4 tint;
    vec4 optics_a;
    vec4 optics_b;
    vec4 optics_c;
    uvec4 meta;
    vec4 optics_d;
    vec4 optics_e;
    vec4 glow;
    vec4 press;
    vec4 pane_rects[8];
    vec4 pane_radii[8];
};

layout(push_constant) uniform GlassPush {
    vec4 destination;
    uint param_index;
    uint veil;
    uint pad1;
    uint pad2;
};

layout(set = 0, binding = 0) uniform sampler2D sharp_tex;
layout(set = 0, binding = 1) uniform sampler2D blur_tex;
layout(std430, set = 0, binding = 2) readonly buffer ParamsBuf {
    GlassParams items[];
};

const uint source_sharp = 2u;
const uint source_none = 3u;
const uint profile_snell = 0u;
const uint profile_rim = 1u;
const uint flag_clamp = 1u << 12;
const uint flag_studio = 1u << 13;
const uint flag_keep_alpha = 1u << 14;
const vec3 luma = vec3(0.2126, 0.7152, 0.0722);

struct View {
    vec4 box;
    vec2 low;
    vec2 high;
};

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 result;

float smin(float a, float b, float k) {
    if (k <= 0.0001) return min(a, b);
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}

float paneDist(vec2 p, vec4 rect, vec4 radii, float expand) {
    vec2 half_size = rect.zw * 0.5;
    vec2 center = p - rect.xy - half_size;
    vec4 r = min(radii * expand, vec4(min(half_size.x, half_size.y)));
    return rounded(center, half_size, r);
}

float sceneDist(vec2 p, GlassParams g, float expand) {
    uint count = max(g.meta.y, 1u);
    float d = paneDist(p, g.pane_rects[0], g.pane_radii[0], expand);
    float merge = g.optics_c.z;
    for (uint i = 1u; i < count; i++) {
        d = smin(d, paneDist(p, g.pane_rects[i], g.pane_radii[i], expand), merge);
    }
    return d;
}

vec2 glassNormal(vec2 p, GlassParams g, float expand) {
    float e = 0.5;
    float dx = sceneDist(p + vec2(e, 0.0), g, expand) - sceneDist(p - vec2(e, 0.0), g, expand);
    float dy = sceneDist(p + vec2(0.0, e), g, expand) - sceneDist(p - vec2(0.0, e), g, expand);
    vec2 grad = vec2(dx, dy);
    float len = length(grad);
    return len > 0.0001 ? grad / len : vec2(0.0);
}

vec4 paneBounds(GlassParams g) {
    vec2 low = g.pane_rects[0].xy;
    vec2 high = low + g.pane_rects[0].zw;
    for (uint i = 1u; i < g.meta.y; i++) {
        low = min(low, g.pane_rects[i].xy);
        high = max(high, g.pane_rects[i].xy + g.pane_rects[i].zw);
    }
    return vec4(low, high - low);
}

float snellLens(float t, float bezel) {
    if (t >= bezel || bezel <= 0.0001) return 0.0;
    float u = 1.0 - max(t, 0.0) / bezel;
    float u2 = u * u;
    float v = max(1.0 - u2 * u2, 0.0);
    float a = sqrt(v * sqrt(v));
    float b = u2 * u;
    float n = length(vec2(a, b));
    if (n <= 0.0001) return 0.0;
    float s = b / n;
    float c = a / n;
    float st = s / 1.5;
    float ct = sqrt(max(1.0 - st * st, 0.0));
    float denom = max(c * ct + s * st, 0.0001);
    return (s * ct - c * st) / denom / 1.1180340;
}

vec3 glassTone(vec4 c, float low, float high, float curve, float sat) {
    float l = dot(c.rgb, luma);
    float t = low * c.a + (high - low) * (1.0 - pow(max(1.0 - l, 0.0), curve));
    float k = (high - low) * sat;
    return clamp(vec3(t) + (c.rgb - vec3(l)) * k, vec3(0.0), vec3(c.a));
}

View viewOf(GlassParams g) {
    View v = View(g.layer_box, vec2(0.0), g.tex_limit.zw);
    if ((g.meta.x & flag_clamp) != 0u) {
        vec2 size = max(v.box.zw, vec2(0.0001));
        vec2 inset = 0.5 / vec2(textureSize(blur_tex, 0));
        vec2 start = (g.edge_box.xy - v.box.xy) / size;
        v.low = max(start + inset, vec2(0.0));
        v.high = max(min(start + g.edge_box.zw / size - inset, v.high), v.low);
    }
    return v;
}

vec4 readAt(View v, vec2 q, float lod) {
    vec2 at = (q - v.box.xy) / max(v.box.zw, vec2(0.0001));
    float room = lod > 0.0 ? 1.5 * exp2(min(ceil(lod), 2.0)) - 0.5 : 0.0;
    vec2 high = max(v.high - room / vec2(textureSize(blur_tex, 0)), v.low);
    return textureLod(blur_tex, clamp(at, v.low, high), lod);
}

vec4 readColumn(View v, vec2 q, float gap) {
    if (gap <= 0.0) return readAt(v, q, 0.0);
    vec4 sum = vec4(0.0);
    float total = 0.0;
    for (int i = -12; i <= 12; i++) {
        float w = exp(-float(i * i) / 72.0);
        sum += readAt(v, q + vec2(0.0, gap * float(i)), 0.0) * w;
        total += w;
    }
    return sum / total;
}

vec4 readSplit(View v, vec2 q, vec2 split, float lod, float scale) {
    vec4 c = readAt(v, q, lod);
    if (length(split) * scale < 0.2) return c;
    c.r = readAt(v, q + split, lod).r;
    c.b = readAt(v, q - split, lod).b;
    return c;
}

float bevelHeight(float x) {
    float s = 1.0 - pow(x, 1.0 / 1.4);
    return sqrt(max(1.0 - s * s, 0.0));
}

vec4 seenThrough(GlassParams g, vec2 p, vec2 n, float depth, float height, vec2 center) {
    uint profile = bitfieldExtract(g.meta.x, 10, 2);
    float band = g.optics_a.x;
    float bend = g.optics_a.y;
    float edge = 1.0 - smoothstep(0.0, band, depth);
    vec2 shift;
    if (profile == profile_snell) {
        shift = -n * (bend * snellLens(depth, band));
    } else if (profile == profile_rim) {
        shift = -n * (bend * pow(edge, g.optics_d.x));
    } else {
        vec2 away = p - center;
        float fall = pow(clamp(1.0 - depth / band, 0.0, 1.0), g.optics_d.x);
        shift = -away / max(length(away), 0.0001) * (bend * fall);
    }
    vec2 q = p + shift;
    float zoom = 1.0 + g.optics_d.y * height;
    if (zoom > 1.0) q = center + (q - center) / zoom;
    View v = viewOf(g);
    vec4 c;
    if (bitfieldExtract(g.meta.x, 8, 2) == source_sharp) {
        vec2 split = shift / zoom * (0.35 * g.optics_d.z);
        float lod = max(mix(0.35, 2.2, pow(edge, 1.3)) - g.optics_e.w, 0.0);
        c = readSplit(v, q, split, lod, uintBitsToFloat(g.meta.z));
    } else {
        c = readColumn(v, q, g.optics_e.z);
    }
    if ((g.meta.x & flag_keep_alpha) == 0u) {
        c = vec4(c.a > 0.0001 ? c.rgb / c.a : c.rgb, 1.0);
    }
    c.rgb = glassTone(c, g.optics_a.z, g.optics_a.w, g.optics_b.x, g.optics_b.y);
    return c + (vec4(g.tint.rgb, 1.0) - c) * g.tint.a;
}

float innerShade(vec2 n, float x) {
    float up = max(-n.y, 0.0);
    float down = max(n.y, 0.0);
    float left = max(-n.x, 0.0);
    float right = max(n.x, 0.0);
    float near = 1.0 - smoothstep(0.024, 0.19, x);
    float wide = 1.0 - smoothstep(0.13, 0.73, x);
    float ring = (x - 0.45) / 0.26;
    float shade = near * (up + 0.6 * left + 0.3 * right + 0.15 * down) * 2.2;
    shade += wide * left * 2.0;
    shade += exp(-ring * ring) * (0.9 * right + 0.5 * up + 0.4 * left + 0.3 * down) * 1.5;
    return 0.1 * shade;
}

float fresnel(float x, float height) {
    float rise = pow(max(x, 0.0001), 1.0 / 1.4 - 1.0) / 1.4;
    float tilt = 0.83 * rise * (1.0 - pow(x, 1.0 / 1.4)) / max(height, 0.0001);
    return 0.02 * pow(max(1.0 - inversesqrt(1.0 + tilt * tilt), 0.0), 6.0);
}

vec4 glassPane(GlassParams g, vec2 p) {
    float d = sceneDist(p, g, 1.0);
    float mask = cover(d);
    if (mask <= 0.0001) return vec4(0.0);
    float depth = max(-d, 0.0);
    bool reads = bitfieldExtract(g.meta.x, 8, 2) != source_none;
    bool studio = (g.meta.x & flag_studio) != 0u;
    float bevel = g.optics_e.x;
    float light = g.optics_e.y;
    float rim_w = g.optics_b.w;
    if (studio) rim_w = max(rim_w, 1.1 / max(uintBitsToFloat(g.meta.z), 0.0001));
    float reach = max(max(bevel, 3.4 * rim_w), reads ? g.optics_a.x : 0.0);
    vec2 n = vec2(0.0);
    if (reads && bitfieldExtract(g.meta.x, 10, 2) == profile_snell) {
        n = glassNormal(p, g, 1.5);
    } else if (depth < reach) {
        n = glassNormal(p, g, 1.0);
    }
    vec4 bounds = paneBounds(g);
    vec2 half_size = max(bounds.zw * 0.5, vec2(0.0001));
    vec2 center = bounds.xy + bounds.zw * 0.5;
    vec2 at = (p - center) / half_size;
    float x = bevel > 0.0 ? min(depth / bevel, 1.0) : 1.0;
    float height = bevelHeight(x);

    vec4 fill = unpackUnorm4x8(g.meta.w);
    vec4 c = vec4(fill.rgb * fill.a, fill.a);
    vec2 hides = vec2(fill.a);
    if (reads) {
        float frost = g.optics_d.w;
        if (veil == 0u) c = mix(seenThrough(g, p, n, depth, height, center), c, frost);
        hides = mix(vec2(1.0, g.tint.a), hides, frost);
    }

    float down = max(n.y, 0.0);
    float lit = abs(dot(n, g.optics_c.xy));
    float line = exp(-(depth * depth) / (rim_w * rim_w));
    float power = 1.0;
    if (studio) {
        float flank = n.x > 0.0 ? 0.9 * exp(-4.0 * at.y * at.y) : 0.55;
        lit = n.x * n.x * flank + 0.2 * down * down;
        line = 1.0 - smoothstep(0.0, 1.6 * rim_w, abs(depth - 1.8 * rim_w));
        power = light;
    }
    vec3 shine = vec3(g.optics_b.z * line * lit * power);
    if (light > 0.0) {
        float top = (1.0 - smoothstep(-0.05, 0.75, at.y)) * (1.0 - 0.12 * at.x) * 0.18 + 0.02;
        c.rgb *= pow(1.0 - vec3(1.0, 1.0, 0.72) * (top * light), vec3(1.0 / 2.2));
        if (x < 1.0) {
            c.rgb *= 1.0 - light * innerShade(n, x);
            shine += light * lit * fresnel(x, height);
            float warm = 0.08 * down * smoothstep(0.72, 0.98, 1.0 - height);
            shine += vec3(1.0, 0.92, 0.86) * (warm * light);
        }
    }
    float bright = min(shine.r, 1.0);
    c.a += (1.0 - c.a) * bright;
    hides += (1.0 - hides) * bright;
    c.rgb = clamp(c.rgb + shine, vec3(0.0), vec3(c.a));

    if (g.glow.w > 0.0) {
        vec2 off = (p - g.glow.xy) / g.glow.z;
        float gain = 1.0 + g.glow.w * exp(-dot(off, off));
        float l = max(dot(c.rgb, luma), 0.0001);
        c.rgb = min(c.rgb * pow(l, 1.0 / gain - 1.0), vec3(c.a));
    }
    float white = g.press.w * clamp(1.0 - length(p - g.press.xy) / g.press.z, 0.0, 1.0);
    c += (vec4(1.0) - c) * white;
    hides += (1.0 - hides) * white;
    float share = mask * g.optics_c.w;
#ifdef ZUI_WORLD
    if (!reads) return c * share;
    c = dithered(c * share, gl_FragCoord.xy);
    if ((g.meta.x & flag_keep_alpha) == 0u) return c;
    hides *= share;
    if (veil != 0u) return vec4(0.0, 0.0, 0.0, hides.y);
    return vec4(c.rgb, (hides.x - hides.y) / max(1.0 - hides.y, 0.0001));
#else
    if (!reads || (g.meta.x & flag_keep_alpha) == 0u) return c * share;
    hides *= share;
    if (veil != 0u) return vec4(0.0, 0.0, 0.0, hides.y);
    return vec4(c.rgb * share, (hides.x - hides.y) / max(1.0 - hides.y, 0.0001));
#endif
}

void main() {
    GlassParams g = items[param_index];
    vec2 p = g.layer_box.xy + uv * g.layer_box.zw;
    uint mode = g.meta.x & 0xffu;
    float alpha = g.optics_c.w;

    if (mode == 0u) {
        result = glassPane(g, p);
        return;
    }

    if (mode == 1u) {
        vec2 half_size = g.edge_box.zw * 0.5;
        float d = rounded(p - g.edge_box.xy - half_size, half_size, g.pane_radii[0]);
        float mask = cover(d);
        vec2 local = (p - g.edge_box.xy) / max(g.edge_box.zw, vec2(0.0001));
        vec2 s0 = g.optics_a.xy;
        vec2 s1 = g.optics_a.zw;
        vec2 dir = s1 - s0;
        float denom = max(dot(dir, dir), 0.0001);
        float frac = clamp(dot(local - s0, dir) / denom, 0.0, 1.0);
        vec2 suv = min(uv, g.tex_limit.xy);
        vec2 buv = min(uv, g.tex_limit.zw);
        vec4 sharp_c = texture(sharp_tex, suv);
        vec4 blur_c = texture(blur_tex, buv);
        vec4 mixed = mix(sharp_c, blur_c, frac);
        mixed.rgb = mix(mixed.rgb, g.tint.rgb * mixed.a, g.tint.a * frac);
#ifdef ZUI_WORLD
        result = dithered(mixed * (mask * alpha), gl_FragCoord.xy);
#else
        result = mixed * (mask * alpha);
#endif
        return;
    }

    vec2 half_size = g.edge_box.zw * 0.5;
    float d = rounded(p - g.edge_box.xy - half_size, half_size, g.pane_radii[0]);
    float mask = cover(d);
    float dist = length(p - g.optics_a.xy);
    float rad = g.optics_a.z;
    float feather = g.optics_a.w;
    float w = smoothstep(rad - feather, rad + feather, dist);
    if (g.optics_c.x > 0.5) w = 1.0 - w;
    vec4 old_c = texture(sharp_tex, min(uv, g.tex_limit.xy));
    vec4 new_c = texture(blur_tex, min(uv, g.tex_limit.zw));
    vec4 blended = mix(new_c, old_c, w);
#ifdef ZUI_WORLD
    result = dithered(blended * (mask * alpha), gl_FragCoord.xy);
#else
    result = blended * (mask * alpha);
#endif
}
