// Up to eight rounded boxes folded left by union, subtract or intersect,
// painted by the `shape` widget.
//
// The formulas and constants match lib/src/runtime/util/shape_geometry.dart
// (roundBoxDistance, smoothMin, smoothMax, combineDistance); keep the two in
// step.
//
// One draw paints one stage: the fill coverage tinted by uFill, or the rim
// coverage tinted by uRim. When uGKind.x is not 0 the stage is tinted by the
// gradient instead; the widget sends only gradients this shader paints
// exactly and draws the rest itself.
//
// Uniform layout (floats, in declaration order):
//   uParams  primitive count, unused, rim width, stage (0 fill, 1 rim)
//   uFill    fill color (straight RGBA, 0-1)
//   uRim     rim color (straight RGBA, 0-1)
//   uP0-uP7  center x, center y, half width, half height per primitive
//   uR0-uR1  corner radius of primitives 0-3 and 4-7
//   uOp0-uOp1  op of primitives 0-3 and 4-7 (0 union, 1 subtract,
//              2 intersect; primitive 0's op is ignored)
//   uK0-uK1  smooth (blend width) of primitives 0-3 and 4-7
//   uGKind   gradient kind (0 none, 1 linear, 2 radial, 3 sweep), tile mode
//            (0 clamp, 1 repeated, 2 mirror, 3 decal), color count (2-8),
//            linear: 1 / dot(end - begin, end - begin), else unused
//   uGGeom   linear: begin x, begin y, end x - begin x, end y - begin y;
//            radial: center x, center y, radius, unused;
//            sweep: center x, center y, bias (-start angle / 2pi),
//            scale (2pi / (end - start angle))
//   uGS0-uGS1  stops of colors 0-3 and 4-7 (non-decreasing, 0-1)
//   uGC0-uGC7  gradient colors (straight RGBA, 0-1)
//
// The gradient follows Impeller's gradient shaders: t from the geometry,
// tiled like IPFloatTile, colors interpolated straight between the stops
// around t, then premultiplied.
#version 460 core

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec4 uParams;
uniform vec4 uFill;
uniform vec4 uRim;
uniform vec4 uP0;
uniform vec4 uP1;
uniform vec4 uP2;
uniform vec4 uP3;
uniform vec4 uP4;
uniform vec4 uP5;
uniform vec4 uP6;
uniform vec4 uP7;
uniform vec4 uR0;
uniform vec4 uR1;
uniform vec4 uOp0;
uniform vec4 uOp1;
uniform vec4 uK0;
uniform vec4 uK1;
uniform vec4 uGKind;
uniform vec4 uGGeom;
uniform vec4 uGS0;
uniform vec4 uGS1;
uniform vec4 uGC0;
uniform vec4 uGC1;
uniform vec4 uGC2;
uniform vec4 uGC3;
uniform vec4 uGC4;
uniform vec4 uGC5;
uniform vec4 uGC6;
uniform vec4 uGC7;

out vec4 fragColor;

const float kOneOverTwoPi = 0.15915494309189535;

float roundBoxDistance(vec2 p, vec4 box, float r) {
  vec2 q = abs(p - box.xy) - box.zw + vec2(r);
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

float smoothMin(float a, float b, float k) {
  if (k <= 0.0) {
    return min(a, b);
  }
  float h = max(k - abs(a - b), 0.0) / k;
  return min(a, b) - h * h * k * 0.25;
}

float smoothMax(float a, float b, float k) {
  return -smoothMin(-a, -b, k);
}

float combine(float d, float b, float op, float k) {
  if (op > 1.5) return smoothMax(d, b, k);
  if (op > 0.5) return smoothMax(d, -b, k);
  return smoothMin(d, b, k);
}

// One segment of the stop search: cb at or past stop b, the straight mix
// between a and b, or acc (the earlier result) before a. Equal stops make a
// hard edge.
vec4 segment(vec4 acc, float t, float a, float b, vec4 ca, vec4 cb) {
  if (t >= b) return cb;
  if (t > a) return mix(ca, cb, (t - a) / (b - a));
  return acc;
}

// Straight gradient color at p; transparent outside a decal gradient.
vec4 gradientAt(vec2 p) {
  float t;
  if (uGKind.x > 2.5) {
    vec2 q = p - uGGeom.xy;
    t = (atan(-q.y, -q.x) * kOneOverTwoPi + 0.5 + uGGeom.z) * uGGeom.w;
  } else if (uGKind.x > 1.5) {
    t = length(p - uGGeom.xy) / uGGeom.z;
  } else {
    t = dot(p - uGGeom.xy, uGGeom.zw) * uGKind.w;
  }

  float tile = uGKind.y;
  if (tile > 2.5) {
    if (t < 0.0 || t > 1.0) return vec4(0.0);
  } else if (tile > 1.5) {
    float t1 = t - 1.0;
    t = abs(t1 - 2.0 * floor(t1 * 0.5) - 1.0);
  } else if (tile > 0.5) {
    t = fract(t);
  } else {
    t = clamp(t, 0.0, 1.0);
  }

  float n = uGKind.z;
  vec4 c = segment(uGC0, t, uGS0.x, uGS0.y, uGC0, uGC1);
  if (n > 2.5) c = segment(c, t, uGS0.y, uGS0.z, uGC1, uGC2);
  if (n > 3.5) c = segment(c, t, uGS0.z, uGS0.w, uGC2, uGC3);
  if (n > 4.5) c = segment(c, t, uGS0.w, uGS1.x, uGC3, uGC4);
  if (n > 5.5) c = segment(c, t, uGS1.x, uGS1.y, uGC4, uGC5);
  if (n > 6.5) c = segment(c, t, uGS1.y, uGS1.z, uGC5, uGC6);
  if (n > 7.5) c = segment(c, t, uGS1.z, uGS1.w, uGC6, uGC7);
  return c;
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  float count = uParams.x;
  float rim = uParams.z;

  float d = 1e9;
  if (count > 0.5) d = roundBoxDistance(p, uP0, uR0.x);
  if (count > 1.5) d = combine(d, roundBoxDistance(p, uP1, uR0.y), uOp0.y, uK0.y);
  if (count > 2.5) d = combine(d, roundBoxDistance(p, uP2, uR0.z), uOp0.z, uK0.z);
  if (count > 3.5) d = combine(d, roundBoxDistance(p, uP3, uR0.w), uOp0.w, uK0.w);
  if (count > 4.5) d = combine(d, roundBoxDistance(p, uP4, uR1.x), uOp1.x, uK1.x);
  if (count > 5.5) d = combine(d, roundBoxDistance(p, uP5, uR1.y), uOp1.y, uK1.y);
  if (count > 6.5) d = combine(d, roundBoxDistance(p, uP6, uR1.z), uOp1.z, uK1.z);
  if (count > 7.5) d = combine(d, roundBoxDistance(p, uP7, uR1.w), uOp1.w, uK1.w);

  // One-pixel antialiased coverage of the fill, or of a rim centred on the
  // edge matching a stroked path of width `rim`.
  bool rimStage = uParams.w > 0.5;
  float coverage = rimStage
      ? (rim > 0.0 ? clamp(rim * 0.5 + 0.5 - abs(d), 0.0, 1.0) : 0.0)
      : clamp(0.5 - d, 0.0, 1.0);
  if (coverage <= 0.0) {
    fragColor = vec4(0.0);
    return;
  }
  vec4 tint = uGKind.x > 0.5 ? gradientAt(p) : (rimStage ? uRim : uFill);
  float a = coverage * tint.a;
  fragColor = vec4(tint.rgb * a, a);
}
