// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
float rounded(vec2 p, vec2 half_size, vec4 radii) {
    vec2 side = p.x > 0.0 ? radii.yz : radii.xw;
    float r = min(p.y > 0.0 ? side.y : side.x, min(half_size.x, half_size.y));
    vec2 q = abs(p) - half_size + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

float cover(float d) {
    return clamp(0.5 - d / max(fwidth(d), 0.0001), 0.0, 1.0);
}

#ifdef ZUI_WORLD
vec4 dithered(vec4 c, vec2 at) {
    float noise = fract(52.9829189 * fract(dot(at, vec2(0.06711056, 0.00583715)))) - 0.5;
    return vec4(clamp(c.rgb + noise * 0.99 / 255.0, vec3(0.0), vec3(c.a)), c.a);
}
#endif
