#include <metal_stdlib>
using namespace metal;

// Shows a flat painting, slid and zoomed. Must match PaintOverCanvasView.Place.
struct PaintedPlace {
    float4 box;     // the left top corner and the size, in points
    float4 screen;  // xy: size of the screen in points, z: dots on the screen for each point
    float4 circle;  // center and radius in dots of the screen; radius 0 draws everywhere
};

struct PaintedPoint {
    float4 position [[position]];
    float2 place;
};

vertex PaintedPoint paintedVertex(uint id [[vertex_id]], constant PaintedPlace &at [[buffer(0)]])
{
    float2 corner = float2(id & 1, id >> 1), p = (at.box.xy + corner * at.box.zw) / at.screen.xy;
    PaintedPoint out;
    out.position = float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1);
    out.place = corner;
    return out;
}

fragment float4 paintedFragment(
    PaintedPoint in [[stage_in]], constant PaintedPlace &at [[buffer(0)]], texture2d<float> picture [[texture(0)]])
{
    if (at.circle.z > 0 && distance(in.position.xy, at.circle.xy) > at.circle.z) { discard_fragment(); }
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    return float4(picture.sample(smooth, in.place).rgb, 1);
}
