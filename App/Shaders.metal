#include <metal_stdlib>
using namespace metal;

// Must match PackedVertex in ArtCore: 28 bytes.
struct PackedVertex {
    packed_float3 position;
    packed_short4 normal;
    packed_uchar4 color;
    packed_uchar4 surface;  // roughness, metallic, mask, clearness
};

// The bones that move a point, and how much each counts. Must match BoneSkin.Weights.
struct BoneWeights {
    uchar4 bones;
    ushort4 shares;  // adding up to 65535
};

// Which way those shares grow. Must match BoneSkin.Slopes.
struct BoneSlopes {
    half4 x, y, z;
};

// Must match the structs of the same names in Renderer.swift.
struct FrameUniforms {
    float4x4 clipFromWorld;
    float4x4 worldFromObject;
    float4x4 worldNormalFromObject;
    float4 eye;
    float4 keyLight;
    float4 up;
    float4 circle;  // center and radius in pixels; radius 0 draws everywhere. w: 1 hides protected parts, -1 shows them like the rest
    float4 look;    // x: how far to fade into the background, y: outline width, zw: picture size in pixels
    float4 tint;    // outline color
    float4 floor;   // x: height, y: spacing of the lines, z: how far they reach, w: 1 for a solid floor
    float4x4 sunFromWorld;
    float4 sun;     // xyz: the way to the light, w: size of one sample of its shadows, 0 for none
    float4 glass;   // x: 1 draws only what is see-through, 0 only what isn't
};

// The light in a scene, when it is being set up or a finished picture is made.
struct Lighting {
    float4 sun;      // rgb; w: 1 when any of this counts
    float4 above;    // colors of the sky, then of the ground
    float4 horizon;
    float4 below;
    float4 corner;   // the line of sight through the bottom left of the picture,
    float4 across;   // and how it changes to the right
    float4 upward;   // and up
    float4 lamps[4];      // xyz: place, w: nearest depth in its shadow map
    float4 lampColors[4]; // as bright as at a distance of 1
    float4 settings;      // x: number of lamps, y: 1 for a finished picture, z: 1 for a plain backdrop
    float4x4 domeFromWorld;
    float4 dome;     // xyz: the way to one part of the sky, w: size of a sample, 0 when there is none
};

struct RingUniforms {
    float4 center;
    float4 across;
    float4 upward;
    float4 color;
    float4 thickness;  // x: share of the radius
};

// MARK: Bones

// Where the bones take a point, or the point as it is when it has none.
static float4x4 bend(
    uint id, device const BoneWeights *weights, constant float4x4 *bones, constant uint &boneCount)
{
    if (boneCount == 0) { return float4x4(1); }
    device const BoneWeights &w = weights[id];
    float4x4 sum = float4x4(0);
    for (int i = 0; i < 4; ++i) {
        float share = float(w.shares[i]) / 65535;
        if (share > 0) { sum += bones[min(uint(w.bones[i]), boneCount - 1)] * share; }
    }
    return sum;
}

// Which way the surface faces once it is bent. Turning the old direction along isn't enough where
// one bone gives way to the next: the surface is stretched there too. So two ways along the
// surface are followed, and it faces straight out of both. Same as BoneSkin.turn.
static float3 turned(
    float3 n, float3 p, float4x4 bent, uint id, device const BoneWeights *weights, constant float4x4 *bones,
    constant uint &boneCount, device const BoneSlopes *slopes)
{
    if (boneCount == 0) { return n; }
    float3 a = normalize(cross(n, abs(n.x) < 0.6 ? float3(1, 0, 0) : float3(0, 1, 0))), b = cross(n, a);
    float3 alongA = (bent * float4(a, 0)).xyz, alongB = (bent * float4(b, 0)).xyz, moved = (bent * float4(p, 1)).xyz;
    device const BoneWeights &w = weights[id];
    device const BoneSlopes &s = slopes[id];
    for (int i = 0; i < 4; ++i) {
        if (w.shares[i] == 0) { continue; }
        float3 slope = float3(s.x[i], s.y[i], s.z[i]);
        float3 away = (bones[min(uint(w.bones[i]), boneCount - 1)] * float4(p, 1)).xyz - moved;
        alongA += away * dot(slope, a);
        alongB += away * dot(slope, b);
    }
    float3 out = cross(alongA, alongB);
    float size = length(out);
    return size > 1e-9 ? out / size : n;
}

// MARK: Model

struct ModelPoint {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float3 color;
    float4 surface;
};

vertex ModelPoint modelVertex(
    uint id [[vertex_id]],
    device const PackedVertex *points [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(1)]],
    device const BoneWeights *weights [[buffer(2)]],
    constant float4x4 *bones [[buffer(3)]],
    constant uint &boneCount [[buffer(4)]],
    device const BoneSlopes *slopes [[buffer(5)]])
{
    device const PackedVertex &p = points[id];
    float4x4 bent = bend(id, weights, bones, boneCount);
    float4 world = frame.worldFromObject * (bent * float4(float3(p.position), 1));
    float3 srgb = float3(uchar3(p.color[0], p.color[1], p.color[2])) / 255;
    ModelPoint out;
    out.position = frame.clipFromWorld * world;
    out.world = world.xyz;
    float3 normal = float3(short3(p.normal[0], p.normal[1], p.normal[2])) / 32767;
    out.normal = (frame.worldNormalFromObject * float4(turned(normal, float3(p.position), bent, id, weights, bones, boneCount, slopes), 0)).xyz;
    out.color = pow(srgb, 2.2);
    out.surface = float4(uchar4(p.surface)) / 255;
    return out;
}

// MARK: Shadows

// What the sun sees. Drawn first, to know later what is in the way of it.
struct ShadowPoint {
    float4 position [[position]];
    float clearness;
};

// Used only for what has glass in it, which light goes through.
fragment void shadowFragment(ShadowPoint in [[stage_in]])
{
    if (in.clearness > 0.05) { discard_fragment(); }
}

vertex ShadowPoint sunVertex(
    uint id [[vertex_id]],
    device const PackedVertex *points [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(1)]],
    device const BoneWeights *weights [[buffer(2)]],
    constant float4x4 *bones [[buffer(3)]],
    constant uint &boneCount [[buffer(4)]])
{
    ShadowPoint out;
    out.position = frame.sunFromWorld * (frame.worldFromObject * (bend(id, weights, bones, boneCount) * float4(float3(points[id].position), 1)));
    out.clearness = float(points[id].surface[3]) / 255;
    return out;
}

// How much of a far light reaches a place, from 0 to 1, with a soft edge.
static float reaches(
    float3 world, float3 normal, constant float4x4 &lightFromWorld, float4 way, depth2d<float> shadows)
{
    constexpr sampler nearer(filter::linear, address::clamp_to_edge, compare_func::less_equal);
    // A step off the surface, so it doesn't shade itself.
    float4 p = lightFromWorld * float4(world + normal * way.w * 2.5, 1);
    float2 place = float2(p.x, -p.y) * 0.5 + 0.5;
    float2 pixel = 1.0 / float2(shadows.get_width(), shadows.get_height());
    float sum = 0;
    for (int y = 0; y < 4; ++y) {
        for (int x = 0; x < 4; ++x) {
            sum += shadows.sample_compare(nearer, place + (float2(x, y) - 1.5) * 1.8 * pixel, saturate(p.z - 0.0005));
        }
    }
    return sum / 16;
}

static float sunlight(float3 world, float3 normal, constant FrameUniforms &frame, depth2d<float> shadows)
{
    if (frame.sun.w <= 0) { return 1; }
    // Sides that face away from the sun are in their own shade.
    return min(
        reaches(world, normal, frame.sunFromWorld, frame.sun, shadows),
        smoothstep(-0.02, 0.22, dot(normal, frame.sun.xyz)));
}

// MARK: Scene light

// One side of the box of pictures a lamp sees around it.
vertex ShadowPoint lampVertex(
    uint id [[vertex_id]],
    device const PackedVertex *points [[buffer(0)]],
    constant float4x4 &clipFromObject [[buffer(1)]],
    device const BoneWeights *weights [[buffer(2)]],
    constant float4x4 *bones [[buffer(3)]],
    constant uint &boneCount [[buffer(4)]])
{
    ShadowPoint out;
    out.position = clipFromObject * (bend(id, weights, bones, boneCount) * float4(float3(points[id].position), 1));
    out.clearness = float(points[id].surface[3]) / 255;
    return out;
}

static float3 skyColor(float3 way, constant Lighting &light)
{
    if (way.y >= 0) { return mix(light.horizon.rgb, light.above.rgb, sqrt(way.y)); }
    return mix(light.horizon.rgb, light.below.rgb, saturate(-way.y * 5));
}

// Light from everywhere but the sun and the lamps.
static float3 skylight(float3 world, float3 n, constant Lighting &light, depth2d<float> dome)
{
    // What the ground throws back.
    float3 color = light.below.rgb * (0.5 - 0.5 * n.y);
    if (light.dome.w > 0) {
        // One part of the sky at a time. A finished picture adds up many.
        float facing = saturate(dot(n, light.dome.xyz));
        if (facing > 0) {
            color += skyColor(light.dome.xyz, light) * facing * 2
                * reaches(world, n, light.domeFromWorld, light.dome, dome);
        }
        return color;
    }
    float3 sky = mix(light.horizon.rgb, light.above.rgb, saturate(0.45 + n.y * 0.35));
    return color + sky * (0.5 + 0.5 * n.y);
}

struct LampShadows {
    depthcube<float> a, b, c, d;
};

static float3 lamplight(float3 world, float3 n, constant Lighting &light, LampShadows shadows)
{
    constexpr sampler nearer(filter::linear, compare_func::greater_equal);
    float3 sum = 0;
    for (int i = 0; i < int(light.settings.x); ++i) {
        float3 way = light.lamps[i].xyz - world;
        float r2 = max(dot(way, way), 1e-5);
        float facing = saturate(dot(n, way) / sqrt(r2));
        if (facing <= 0) { continue; }
        // The distance along whichever of the six ways it is looked at from.
        float3 from = -way - n * sqrt(r2) * -0.012;
        float3 size = abs(from);
        float depth = light.lamps[i].w / max(size.x, max(size.y, size.z)) * 1.004;
        float seen;
        switch (i) {
        case 0: seen = shadows.a.sample_compare(nearer, from, depth); break;
        case 1: seen = shadows.b.sample_compare(nearer, from, depth); break;
        case 2: seen = shadows.c.sample_compare(nearer, from, depth); break;
        default: seen = shadows.d.sample_compare(nearer, from, depth); break;
        }
        sum += light.lampColors[i].rgb * facing * seen / (r2 + light.lampColors[i].w);
    }
    return sum;
}

// Keeps bright places from turning flat white.
static float3 tone(float3 c)
{
    float3 over = max(c - 0.6, 0);
    return min(c, 0.6) + 0.4 * (1 - exp(-over / 0.4));
}

static void clipToCircle(float2 pixel, float4 circle)
{
    if (circle.z > 0 && distance(pixel, circle.xy) > circle.z) { discard_fragment(); }
}

// Studio light that stays with the viewer, so a form always reads the same way however the
// model is turned.
fragment float4 modelFragment(
    ModelPoint in [[stage_in]], constant FrameUniforms &frame [[buffer(1)]],
    constant Lighting &lighting [[buffer(2)]], depth2d<float> shadows [[texture(0)]],
    depth2d<float> dome [[texture(1)]], depthcube<float> lampA [[texture(2)]], depthcube<float> lampB [[texture(3)]],
    depthcube<float> lampC [[texture(4)]], depthcube<float> lampD [[texture(5)]])
{
    clipToCircle(in.position.xy, frame.circle);
    // What is hidden leaves a faint veil of dots, so it reads as out of the way and not as a hole.
    if (frame.circle.w > 0 && in.surface.z > 0.5) {
        uint2 spot = uint2(in.position.xy) % 9;
        if (any(spot > 1)) { discard_fragment(); }
    }
    float clearness = in.surface.w;
    if ((clearness > 0.05) != (frame.glass.x > 0)) { discard_fragment(); }
    float3 n = normalize(in.normal);
    float3 v = normalize(frame.eye.xyz - in.world);
    // The inside of the far wall of something made of glass.
    if (frame.glass.x > 0 && dot(n, v) < 0) { n = -n; }
    bool isStaged = lighting.sun.w > 0;
    float3 l = isStaged ? frame.sun.xyz : frame.keyLight.xyz;
    float3 h = normalize(l + v);

    float key = saturate((dot(n, l) + 0.15) / 1.15);
    float sky = dot(n, frame.up.xyz) * 0.5 + 0.5;
    float3 fill = mix(float3(0.10, 0.085, 0.08), float3(0.26, 0.30, 0.38), sky);
    // In a place, a sun that stays put throws shadows, to show what stands on what.
    float sun = sunlight(in.world, n, frame, shadows);
    key *= mix(0.42, 1.0, sun);
    fill *= mix(0.72, 1.0, sun);
    float3 light = float3(1.0, 0.95, 0.88) * key * 1.05 + fill;
    float3 keyColor = 1;
    if (isStaged) {
        key = saturate(dot(n, l)) * sun;
        keyColor = lighting.sun.rgb;
        light = keyColor * key + skylight(in.world, n, lighting, dome)
            + lamplight(in.world, n, lighting, { lampA, lampB, lampC, lampD });
    }

    float roughness = clamp(in.surface.x, 0.08, 1.0);
    float metallic = in.surface.y;
    float shine = exp2(mix(9.0, 2.5, roughness));
    float3 base = in.color;
    float3 mirrorTint = mix(float3(0.04), base, metallic);
    float facing = saturate(dot(n, v));
    float3 fresnel = mirrorTint + (1 - mirrorTint) * pow(1 - facing, 5.0) * (1 - roughness);
    float3 glint = fresnel * pow(saturate(dot(n, h)), shine) * (shine + 2) * 0.16 * key * keyColor;

    // A made-up room to reflect: dark below, a bright sky above with a soft edge between.
    float3 away = reflect(-v, n);
    float high = dot(away, frame.up.xyz);
    float blur = 0.15 + roughness;
    float3 around = mix(float3(0.07, 0.06, 0.055), float3(0.72, 0.80, 0.95), smoothstep(-blur, blur + 0.35, high));
    if (isStaged) { around = mix(skyColor(away, lighting), skylight(in.world, n, lighting, dome), roughness); }
    around *= (1 - roughness) * (1 - roughness * 0.5);

    float rim = isStaged ? 0 : pow(1 - facing, 3.0) * saturate(0.4 + sky * 0.6) * 0.22;
    float3 color = base * (1 - metallic * 0.75) * light + glint + around * fresnel + rim * float3(0.55, 0.65, 0.85);
    if (isStaged) { color = tone(color); }
    // A lamp shines rather than being shone on.
    if (frame.glass.y > 0) { color = frame.tint.rgb; }
    // What is protected looks as if it were under a blue cloth, whatever color it is.
    float3 cloth = float3(0.05, 0.13, 0.27) * (0.35 + 1.3 * dot(color, float3(0.3, 0.5, 0.2)));
    color = mix(color, cloth, frame.circle.w < 0 ? 0 : in.surface.z);
    color = mix(color, float3(0.05, 0.054, 0.066) + color * 0.12, frame.look.x);
    // Glass takes its color from what it lets through, and is most solid at its edges.
    float alpha = frame.glass.x > 0
        ? saturate(1 - clearness * (0.95 - 0.55 * pow(1 - facing, 2.5)) + dot(glint + around * fresnel, float3(0.5))) : 1;
    return float4(color, alpha);
}

// MARK: Outline of what is picked

// The far side of the shape, pushed outward on screen, so only a rim of it shows.
vertex float4 outlineVertex(
    uint id [[vertex_id]],
    device const PackedVertex *points [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(1)]],
    device const BoneWeights *weights [[buffer(2)]],
    constant float4x4 *bones [[buffer(3)]],
    constant uint &boneCount [[buffer(4)]],
    device const BoneSlopes *slopes [[buffer(5)]])
{
    device const PackedVertex &p = points[id];
    float4x4 bent = bend(id, weights, bones, boneCount);
    float4 place = frame.clipFromWorld * (frame.worldFromObject * (bent * float4(float3(p.position), 1)));
    float3 normal = float3(short3(p.normal[0], p.normal[1], p.normal[2])) / 32767;
    normal = turned(normal, float3(p.position), bent, id, weights, bones, boneCount, slopes);
    float2 out = (frame.clipFromWorld * float4((frame.worldNormalFromObject * float4(normal, 0)).xyz, 0)).xy;
    out *= frame.look.zw;
    float size = length(out);
    if (size > 1e-6) { place.xy += out / size * frame.look.y * 2 / frame.look.zw * place.w; }
    // A touch nearer, so the floor or wall it rests against doesn't hide the line.
    place.z *= 1.004;
    return place;
}

fragment float4 outlineFragment(float4 position [[position]], constant FrameUniforms &frame [[buffer(1)]])
{
    clipToCircle(position.xy, frame.circle);
    return frame.tint;
}

// MARK: Floor

struct FloorPoint {
    float4 position [[position]];
    float3 world;
};

vertex FloorPoint floorVertex(uint id [[vertex_id]], constant FrameUniforms &frame [[buffer(1)]])
{
    float2 corner = float2(id & 1, id >> 1) * 2 - 1;
    FloorPoint out;
    out.world = float3(corner.x * frame.floor.z, frame.floor.x, corner.y * frame.floor.z);
    out.position = frame.clipFromWorld * float4(out.world, 1);
    return out;
}

// Faint squares to stand on, so near and far can be told apart. They fade with distance and
// when seen from below.
fragment float4 floorFragment(
    FloorPoint in [[stage_in]], constant FrameUniforms &frame [[buffer(1)]],
    constant Lighting &lighting [[buffer(2)]], depth2d<float> shadows [[texture(0)]],
    depth2d<float> dome [[texture(1)]], depthcube<float> lampA [[texture(2)]], depthcube<float> lampB [[texture(3)]],
    depthcube<float> lampC [[texture(4)]], depthcube<float> lampD [[texture(5)]])
{
    clipToCircle(in.position.xy, frame.circle);
    float2 place = in.world.xz / frame.floor.y;
    float2 width = fwidth(place);
    float2 away = abs(fract(place - 0.5) - 0.5) / max(width, 1e-5);
    float line = 1 - saturate(min(away.x, away.y) - 0.2);
    // The middle line, where the mirror is.
    float middle = 1 - saturate(abs(place.x) / max(width.x, 1e-5) - 0.6);
    float fade = saturate(1 - length(in.world.xz) / frame.floor.z);
    float3 sight = normalize(frame.eye.xyz - in.world);
    fade *= fade * saturate(sight.y * 4) * saturate(1.3 - max(width.x, width.y) * 2);
    float3 color = mix(float3(0.45, 0.5, 0.62), float3(1.0, 0.62, 0.25), middle);
    if (lighting.sun.w > 0) {
        float3 up = float3(0, 1, 0);
        float3 light = lighting.sun.rgb * frame.sun.y * sunlight(in.world, up, frame, shadows)
            + skylight(in.world, up, lighting, dome) + lamplight(in.world, up, lighting, { lampA, lampB, lampC, lampD });
        float3 ground = mix(float3(0.34, 0.33, 0.32), float3(0.5), line * (lighting.settings.y > 0 ? 0 : 0.25));
        // Runs out into the haze where the ground meets the sky.
        float far = saturate(1 - length(in.world.xz) / frame.floor.z);
        return float4(tone(ground * light), smoothstep(0, 0.55, far) * step(0.0, sight.y));
    }
    if (frame.floor.w > 0) {
        // A real floor: a soft surface, and no mirror line, since a room has no middle.
        float ground = 0.55 * fade;
        float3 surface = mix(float3(0.075, 0.08, 0.10), float3(0.30, 0.33, 0.40), line * 0.5);
        float shade = (1 - sunlight(in.world, float3(0, 1, 0), frame, shadows)) * saturate(sight.y * 4);
        return float4(mix(surface, float3(0.012, 0.013, 0.018), shade), max(ground, shade * 0.6));
    }
    return float4(color, max(line * 0.20, middle * 0.55) * fade);
}

// MARK: Drawing sheet

struct SheetPoint {
    float4 position [[position]];
    float2 place;
};

vertex SheetPoint sheetVertex(
    uint id [[vertex_id]],
    constant RingUniforms &sheet [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(1)]])
{
    float2 corner = float2(id & 1, id >> 1) * 2 - 1;
    SheetPoint out;
    out.place = corner;
    out.position = frame.clipFromWorld
        * float4(sheet.center.xyz + sheet.across.xyz * corner.x + sheet.upward.xyz * corner.y, 1);
    return out;
}

// See-through, with light squares and a brighter edge, like tracing paper on a light table.
fragment float4 sheetFragment(
    SheetPoint in [[stage_in]],
    constant RingUniforms &sheet [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(1)]])
{
    clipToCircle(in.position.xy, frame.circle);
    if (sheet.thickness.x > 0) {
        // Only around the finger, so there are no edges to take for something real.
        float2 squares = in.place * sheet.thickness.x + sheet.thickness.yz;
        float2 far = abs(fract(squares - 0.5) - 0.5) / max(fwidth(squares), 1e-5);
        float ink = 1 - saturate(min(far.x, far.y) - 0.2);
        float fade = 1 - smoothstep(0.35, 1.0, length(in.place));
        return float4(sheet.color.rgb, (0.10 + ink * 0.22) * fade);
    }
    float2 place = in.place * 8;
    float2 width = max(fwidth(place), 1e-5);
    float2 away = abs(fract(place - 0.5) - 0.5) / width;
    float line = 1 - saturate(min(away.x, away.y) - 0.2);
    float2 edge = (1 - abs(in.place)) * 8 / width;
    float rim = 1 - saturate(min(edge.x, edge.y) - 1.5);
    return float4(sheet.color.rgb, 0.05 + line * 0.07 + rim * 0.4);
}

// MARK: Background

struct ScreenPoint {
    float4 position [[position]];
    float2 place;
};

vertex ScreenPoint backgroundVertex(uint id [[vertex_id]])
{
    float2 place = float2((id << 1) & 2, id & 2);
    ScreenPoint out;
    // Depth 0 is infinitely far away.
    out.position = float4(place * 2 - 1, 0, 1);
    out.place = place;
    return out;
}

fragment float4 backgroundFragment(
    ScreenPoint in [[stage_in]], constant FrameUniforms &frame [[buffer(1)]],
    constant Lighting &lighting [[buffer(2)]])
{
    clipToCircle(in.position.xy, frame.circle);
    if (lighting.sun.w > 0 && lighting.settings.z == 0) {
        float3 way = normalize(
            lighting.corner.xyz + lighting.across.xyz * in.place.x + lighting.upward.xyz * in.place.y);
        float near = saturate(dot(way, frame.sun.xyz));
        float3 color = skyColor(way, lighting)
            + lighting.sun.rgb * (pow(near, 900.0) * 3 + pow(near, 12.0) * 0.10) * step(0.0, way.y);
        return float4(tone(color), 1);
    }
    float glow = saturate(1 - distance(in.place, float2(0.5, 0.56)) * 1.25);
    float3 color = mix(float3(0.010, 0.011, 0.015), float3(0.060, 0.064, 0.082), glow * glow);
    // A little noise, so the gradient doesn't show bands.
    float noise = fract(sin(dot(in.position.xy, float2(12.9898, 78.233))) * 43758.5453);
    return float4(color + (noise - 0.5) * 0.002, 1);
}

// MARK: Brush ring

struct RingPoint {
    float4 position [[position]];
};

vertex RingPoint ringVertex(
    uint id [[vertex_id]],
    constant RingUniforms &ring [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(1)]])
{
    float angle = float(id / 2) / 64 * 2 * M_PI_F;
    float reach = (id & 1) ? 1 + ring.thickness.x : 1;
    float3 world = ring.center.xyz
        + (ring.across.xyz * cos(angle) + ring.upward.xyz * sin(angle)) * reach;
    RingPoint out;
    out.position = frame.clipFromWorld * float4(world, 1);
    return out;
}

fragment float4 ringFragment(
    RingPoint in [[stage_in]],
    constant RingUniforms &ring [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(1)]])
{
    clipToCircle(in.position.xy, frame.circle);
    return ring.color;
}

// MARK: Adding up a finished picture

fragment float4 addFragment(
    ScreenPoint in [[stage_in]], texture2d<float> one [[texture(0)]], constant float &share [[buffer(0)]])
{
    return float4(one.read(uint2(in.position.xy)).rgb * share, share);
}

fragment float4 copyFragment(ScreenPoint in [[stage_in]], texture2d<float> sum [[texture(0)]])
{
    // Half a step of noise, so that a smooth sky has no bands.
    float noise = fract(52.9829189 * fract(dot(in.position.xy, float2(0.06711056, 0.00583715)))) - 0.5;
    float3 color = max(sum.read(uint2(in.position.xy)).rgb, 0);
    // The same step at every brightness, as it is stored.
    return float4(pow(max(pow(color, 1 / 2.2) + noise / 255, 0), 2.2), 1);
}

// MARK: What a picture shows

// Which thing it is, and how far away.
fragment float2 mapFragment(ModelPoint in [[stage_in]], constant FrameUniforms &frame [[buffer(1)]])
{
    return float2(frame.look.x, distance(frame.eye.xyz, in.world));
}

fragment float2 mapFloorFragment(FloorPoint in [[stage_in]], constant FrameUniforms &frame [[buffer(1)]])
{
    // Far out the floor has faded into the sky.
    if (length(in.world.xz) > frame.floor.z * 0.8 || frame.eye.y < in.world.y) { discard_fragment(); }
    return float2(frame.look.x, distance(frame.eye.xyz, in.world));
}
