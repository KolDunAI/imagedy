#version 460 core
// One pass of AdjustmentGpu: recolours the picture through a 3D table and,
// or, puts another picture on it. Colours are not premultiplied, as in the
// compositor (lib/engine/compositor.dart), whose maths this repeats.
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
uniform float uCells;      // side of the table
uniform float uAmount;     // strength of the correction, 0 = none
uniform float uHasMask;
uniform float uTop;        // 0 none, 1 over, 2 only where the picture is
uniform float uTopOpacity;
uniform sampler2D uBase;
uniform sampler2D uTable;  // slices of blue side by side, red across
uniform sampler2D uMask;
uniform sampler2D uTopImage;

out vec4 fragColor;

vec3 entry(vec3 i) {
  return texture(uTable, vec2((i.b * uCells + i.r + 0.5) / (uCells * uCells),
                              (i.g + 0.5) / uCells)).rgb;
}

// Tetrahedral: four entries, and greys are read along the grey diagonal.
vec3 lookUp(vec3 c) {
  vec3 p = clamp(c, 0.0, 1.0) * (uCells - 1.0);
  vec3 i = min(floor(p), uCells - 2.0);
  vec3 f = p - i;
  vec3 g = step(f.yzx, f.xyz);
  vec3 l = 1.0 - g;
  vec3 i1 = min(g.xyz, l.zxy);
  vec3 i2 = max(g.xyz, l.zxy);
  float a = max(f.r, max(f.g, f.b));
  float d = min(f.r, min(f.g, f.b));
  float m = f.r + f.g + f.b - a - d;
  return (1.0 - a) * entry(i) + (a - m) * entry(i + i1) +
         (m - d) * entry(i + i2) + d * entry(i + 1.0);
}

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  vec4 c = texture(uBase, uv);
  if (uAmount > 0.0 && c.a > 0.0) {
    float t = uAmount;
    if (uHasMask > 0.5) t *= texture(uMask, uv).r;
    c.rgb = mix(c.rgb, lookUp(c.rgb), t);
  }
  if (uTop > 0.5) {
    vec4 s = texture(uTopImage, uv);
    float sa = s.a * uTopOpacity;
    if (uTop > 1.5) {
      if (c.a > 0.0) c.rgb = mix(c.rgb, s.rgb, sa);
    } else if (sa > 0.0) {
      float keep = c.a * (1.0 - sa);
      c = vec4((s.rgb * sa + c.rgb * keep) / (sa + keep), sa + keep);
    }
  }
  fragColor = c;
}
