#include <metal_stdlib>
using namespace metal;

// Must match PackedVertex in ArtCore: 32 bytes.
struct PackedVertex {
    packed_float3 position;
    packed_short4 normal;   // w: how much it glows
    packed_uchar4 color;
    packed_uchar4 surface;  // roughness, metallic, mask, clearness
    packed_uchar4 more;     // what it is made of, the size of that, how worn it is, and one to spare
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
    float4 eye;     // w: how many times farther back the eye is than in the usual view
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
    float4 above;    // colors of the sky, then of the ground. w: light from the viewer, to work by at night
    float4 horizon;
    float4 below;
    float4 corner;   // the line of sight through the bottom left of the picture,
    float4 across;   // and how it changes to the right
    float4 upward;   // and up
    float4 settings;      // x: number of lamps, y: 1 for a finished picture, z: 1 for a plain backdrop, w: lamps with shadows
    float4x4 domeFromWorld;
    float4 dome;     // xyz: the way to one part of the sky, w: size of a sample, 0 when there is none, below 0 for
                     // a look straight up that stands for all of the sky
    float4 air;      // x: how thick the haze is, y: where it begins, z: how deep it goes, w: which part of it is looked at
};

// Something that lights up what is around it. Must match Renderer.Lamp.
struct Lamp {
    float4 place;  // xyz: place, w: nearest depth in its shadow map
    float4 color;  // as bright as at a distance of 1, w: keeps what is right next to it from burning out
    float4 halo;   // xyz: color of the light in the air around it, w: how far that reaches
    float4 way;    // xyz: the way the spot faces, for light thrown back by a surface. w: 1 for those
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

// MARK: What things are made of

// The same sums as Patterns.swift, which says what each of them means.
struct Made {
    float3 tint;
    float3 other;
    float share;
    float height;
    float rough;
};

static float hash(float x, float y, float z)
{
    uint h = uint(int(x)) * 0x9E3779B1u ^ uint(int(y)) * 0x85EBCA77u ^ uint(int(z)) * 0xC2B2AE3Du;
    h = (h ^ h >> 15) * 0x2C1B3C6Du;
    h = (h ^ h >> 12) * 0x297A2D39u;
    return float((h ^ h >> 15) & 0xFFFFu) / 65535;
}

static float noise(float3 p)
{
    float3 i = floor(p), f = p - i, u = f * f * (3 - f * 2);
    float a = mix(mix(hash(i.x, i.y, i.z), hash(i.x + 1, i.y, i.z), u.x), mix(hash(i.x, i.y + 1, i.z), hash(i.x + 1, i.y + 1, i.z), u.x), u.y);
    float b = mix(mix(hash(i.x, i.y, i.z + 1), hash(i.x + 1, i.y, i.z + 1), u.x), mix(hash(i.x, i.y + 1, i.z + 1), hash(i.x + 1, i.y + 1, i.z + 1), u.x), u.y);
    return mix(a, b, u.z);
}

static float cloud(float3 p)
{
    return noise(p) * 0.5 + noise(p * 2.03 + 7.1) * 0.27 + noise(p * 4.1 + 3.7) * 0.15 + noise(p * 8.3 + 1.3) * 0.08;
}

struct Cell { float edge; float own; float3 id; };

static Cell cells(float3 p, float3 n, float3 size, float offset)
{
    float row = floor(p.y / size.y);
    float3 q = p / size;
    q.x += offset * row + hash(row, 3, 1) * offset * 0.3;
    q.z += offset * row + hash(row, 5, 2) * offset * 0.3;
    Cell c;
    c.id = float3(floor(q.x), row, floor(q.z));
    float3 f = q - c.id, slope = sqrt(max(1 - n * n, 0));
    float3 gap = min(f, 1 - f) * size / max(slope, 1e-3) + select(float3(0), float3(9), slope < 0.25);
    c.edge = min(gap.x, min(gap.y, gap.z));
    c.own = hash(c.id.x, c.id.y, c.id.z);
    return c;
}

// The nearest middle, the one after it, and a number of its own.
static float3 pebbles(float3 p)
{
    float3 i = floor(p);
    float best = 1e9, next = 1e9, own = 0;
    for (int x = -1; x <= 1; ++x) { for (int y = -1; y <= 1; ++y) { for (int z = -1; z <= 1; ++z) {
        float3 c = i + float3(x, y, z);
        float d = length(c + float3(hash(c.x, c.y, c.z), hash(c.y, c.z, c.x + 9), hash(c.z, c.x, c.y + 17)) - p);
        if (d < best) { next = best; best = d; own = hash(c.x, c.y + 5, c.z); } else if (d < next) { next = d; }
    } } }
    return float3(best, next, own);
}

static Made timber(float3 q, float seed, float bend)
{
    float wave = cloud(float3(q.x * 0.22, q.y * 0.8, q.z * 0.8) + seed * 13);
    float across = length(float2(q.y + bend + wave * 0.9, q.z + bend * 0.7 + wave * 0.6));
    float ring = fract(across * 3.2), line = smoothstep(0.0, 0.75, ring) * (1 - smoothstep(0.82, 1.0, ring));
    float fiber = noise(float3(q.x * 0.9, q.y * 15, q.z * 15));
    return { float3(1, 0.96 + 0.05 * line, 0.92 + 0.1 * line) * ((0.6 + 0.42 * line) * (0.74 + 0.46 * fiber) * (0.82 + 0.4 * wave)),
        float3(0), 0, line * 0.03 + fiber * 0.035, 0 };
}

static float flower(float u, float v)
{
    float w = 1.25, h = 1.9, row = floor(v / h * 2), s = u / w + 0.5 * (row - 2 * floor(row / 2));
    float x = (s - floor(s) - 0.5) * w, y = (v / h * 2 - row - 0.5) * h / 2;
    float r = length(float2(x, y * 0.9)), petals = 0.2 + 0.11 * cos(atan2(y * 0.9, x) * 6);
    float heart = (1 - smoothstep(petals - 0.02, petals + 0.01, r)) * smoothstep(0.05, 0.075, r);
    float t = u / w * 2 * M_PI_F, sway = cos(v / h * 2 * M_PI_F) * 0.5;
    float one = abs(sin(t * 0.5 + sway * 1.5)), two = abs(sin(t * 0.5 - sway * 1.5 + M_PI_F / 2));
    return max(heart, max(1 - smoothstep(0.05, 0.11, one), 1 - smoothstep(0.05, 0.11, two)));
}

static float3 alongGrain(float3 v, uint axis) { return axis == 0 ? v.xyz : axis == 1 ? v.yzx : v.zxy; }

static Made made(uint kind, float3 p, float3 n, float up, uint axis)
{
    Made out = { float3(1), float3(0), 0, 0, 0 };
    switch (kind) {
    case 1: {  // stone
        float a = cloud(p * 0.7), b = cloud(p * 2.6 + 11), crease = smoothstep(0.0, 0.09, abs(a - 0.47));
        out.tint = (0.62 + 0.75 * b) * (0.72 + 0.28 * crease);
        out.height = a * 0.5 + b * 0.28 + crease * 0.05;
        break;
    }
    case 15: {  // cracked
        float3 w = float3(noise(p * 1.7), noise(p * 1.7 + 5), noise(p * 1.7 + 9)) * 0.5, c = pebbles(p * 0.8 + w);
        float fine = cloud(p * 3), open = smoothstep(0.015, 0.09, c.y - c.x);
        out.tint = (0.8 + 0.3 * c.z) * (0.75 + 0.5 * fine) * (0.28 + 0.72 * open);
        out.height = open * 0.16 + fine * 0.07;
        break;
    }
    case 2: case 3: {  // blocks, and the same with moss
        Cell c = cells(p, n, float3(1.9, 1, 1.9), 0.5);
        float fine = cloud(p * 2.3), wear = cloud(p * 0.5), e = c.edge + (fine - 0.5) * 0.06;
        float open = smoothstep(0.015, 0.05, e), around = smoothstep(0.0, 0.2, e), warm = hash(c.id.z, c.id.x, c.id.y + 31);
        out.tint = float3(1 + 0.05 * (warm - 0.5), 1, 1 - 0.1 * (warm - 0.5))
            * ((0.68 + 0.5 * c.own) * (0.66 + 0.68 * fine) * (0.8 + 0.4 * wear) * (0.3 + 0.7 * open));
        out.height = around * 0.16 + fine * 0.09 + c.own * 0.03;
        if (kind == 3) {
            float m = smoothstep(0.5, 0.72, cloud(p * 0.9 + 4) + max(up, 0.0) * 0.42 + (1 - around) * 0.14 - 0.06), leaf = cloud(p * 7);
            out.share = m;
            out.other = float3(0.055, 0.105, 0.022) * (0.45 + 1.4 * leaf);
            out.height += m * (0.05 + leaf * 0.09);
        }
        break;
    }
    case 4: {  // bricks
        Cell c = cells(p, n, float3(2.1, 0.72, 2.1), 0.5);
        float fine = cloud(p * 3.3), open = smoothstep(0.03, 0.065, c.edge + (fine - 0.5) * 0.035), hue = hash(c.id.z, c.id.x, c.id.y + 31);
        out.tint = float3(1, 0.85 + 0.3 * hue, 0.8 + 0.4 * hue) * ((0.55 + 0.75 * c.own) * (0.72 + 0.56 * fine));
        out.share = 1 - open;
        out.other = float3(0.30, 0.27, 0.23) * (0.5 + 0.9 * fine);
        out.height = open * 0.11 + fine * 0.05;
        break;
    }
    case 5: {  // marble
        float a = cloud(p * 0.55), b = cloud(p * 1.3 + 21);
        float wave = abs(sin((p.x + p.y * 0.7 + p.z * 0.5) * 0.8 + a * 9)), thin = abs(sin((p.x * 0.6 - p.y + p.z) * 1.7 + b * 11));
        float v = saturate(pow(1 - wave, 5.0) * (0.45 + 1.1 * b) + pow(1 - thin, 9.0) * 0.45);
        out.tint = float3(1 - 0.66 * v, 1 - 0.64 * v, 1 - 0.58 * v) * (0.84 + 0.3 * a);
        break;
    }
    case 6: {  // wood
        float3 q = alongGrain(p, axis);
        out = timber(q, 0, noise(float3(q.x * 0.35, 0, 0)) * 0.5);
        break;
    }
    case 7: {  // planks
        float3 q = alongGrain(p, axis), m = alongGrain(n, axis);
        Cell c = cells(float3(q.y, 0.5, q.z), float3(m.y, 0, m.z), float3(1, 1e4, 1), 0);
        float along = q.x / 7 + hash(c.id.x, 2, c.id.z), part = floor(along), end = min(along - part, 1 - along + part) * 7;
        float own = hash(c.id.x, part, c.id.z), e = min(c.edge, end);
        out = timber(q + float3(0, own * 17, own * 31), own, 0);
        out.tint *= (0.62 + 0.62 * own) * (0.22 + 0.78 * smoothstep(0.012, 0.04, e));
        out.height = out.height * 0.6 + smoothstep(0.0, 0.09, e) * 0.1;
        break;
    }
    case 8: case 9: {  // tiles, and a chessboard of them
        Cell c = cells(p, n, float3(1), 0);
        float fine = cloud(p * 2.1), open = smoothstep(0.012, 0.03, c.edge);
        float shade = 0.84 + 0.2 * c.own + 0.22 * (cloud(p * 1.1 + c.own * 40) - 0.5);
        if (kind == 9) {
            float sum = c.id.x + (abs(n.y) > 0.7 ? 0 : c.id.y) + c.id.z;
            if (sum - 2 * floor(sum / 2) > 0.5) { shade *= 0.13; }
        }
        out.tint = float3(shade);
        out.share = 1 - open;
        out.other = float3(0.075, 0.07, 0.065) * (0.6 + 0.8 * fine);
        out.height = smoothstep(0.0, 0.045, c.edge) * 0.035;
        out.rough = (1 - open) * 0.6 + (fine - 0.5) * 0.14;
        break;
    }
    case 10: {  // shingles
        float u = abs(n.x) < abs(n.z) ? p.x : p.z, v = abs(n.y) > 0.94 ? (abs(n.x) < abs(n.z) ? p.z : p.x) : p.y;
        float row = floor(v / 0.62), s = u + 0.5 * (row - 2 * floor(row / 2)), i = floor(s), x = s - i - 0.5, y = v / 0.62 - row;
        float low = 0.34 - sqrt(max(0.0, 0.25 - x * x)) * 0.66;
        bool isNext = y < low;
        float own = isNext ? hash(i + (x > 0 ? 1 : 0) + 40, row - 1, 2) : hash(i, row, 2), fine = cloud(p * 3.1);
        float edge = isNext ? (low - y) * 0.217 : min((y - low) * 0.62, 0.5 - abs(x));
        out.tint = float3((0.62 + 0.6 * own) * (0.75 + 0.5 * fine) * (0.3 + 0.7 * smoothstep(0.0, 0.06, edge)));
        out.height = isNext ? -0.02 - y * 0.1 : 0.16 - y * 0.12 + fine * 0.03;
        break;
    }
    case 11: case 12: {  // cloth, and the same with flowers woven in
        float u = abs(n.x) < abs(n.z) || abs(n.y) > 0.8 ? p.x : p.z, v = abs(n.y) > 0.8 ? p.z : p.y;
        float weave = sin(u * 62) * sin(v * 62), fold = cloud(p * 0.6);
        out.tint = float3((0.82 + 0.36 * fold) * (0.95 + 0.06 * weave));
        out.height = weave * 0.004 + fold * 0.1;
        if (kind == 12) {
            float m = flower(u, v);
            out.share = m * 0.82;
            out.other = float3(0.62, 0.34, 0.07) * (0.72 + 0.5 * noise(p * 9));
            out.height += m * 0.012;
            out.rough = m * -0.35;
        }
        break;
    }
    case 13: {  // hammered
        float3 c = pebbles(p * 2.2);
        out.tint = float3(0.86 + 0.24 * c.z);
        out.height = c.x * c.x * 0.11;
        out.rough = (noise(p * 3) - 0.5) * 0.12;
        break;
    }
    case 14: {  // ground
        float a = cloud(p * 0.8), b = cloud(p * 5), green = smoothstep(0.46, 0.62, a + max(up, 0.0) * 0.06);
        float3 c = pebbles(p * 1.5);
        out.tint = float3((0.5 + 0.95 * b) * (0.75 + 0.4 * c.z));
        out.share = green * 0.85;
        out.other = float3(0.06, 0.115, 0.025) * (0.35 + 1.5 * b);
        out.height = a * 0.3 + b * 0.16 + (1 - smoothstep(0.1, 0.4, c.x)) * 0.08 * (1 - green);
        break;
    }
    default: break;
    }
    return out;
}

// MARK: Model

struct ModelPoint {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float3 color;
    float4 surface;
    float glow;
    // Where it is on the thing itself, so that what it is made of goes along when it moves.
    float3 place;
    float3 facing;
    uint made [[flat]];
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
    out.glow = float(p.normal[3]) / 32767;
    // Stretching a wall gives it more bricks, and making all of it bigger gives it bigger ones.
    float4x4 m = frame.worldFromObject;
    float3 size = float3(length(m[0].xyz), length(m[1].xyz), length(m[2].xyz));
    out.place = float3(p.position) * size / max(pow(size.x * size.y * size.z, 1.0 / 3), 1e-9);
    out.facing = normal / max(size, 1e-9);
    out.made = uint(p.more[0]) | uint(p.more[1]) << 8;
    return out;
}

// MARK: Shadows

// What the sun sees. Drawn first, to know later what is in the way of it.
struct ShadowPoint {
    float4 position [[position]];
    float clearness;
};

// Used only for what has glass in it, which light goes through, or glows, which is where it comes from.
fragment void shadowFragment(ShadowPoint in [[stage_in]])
{
    if (in.clearness > 0.05) { discard_fragment(); }
}

// How much light a point lets through. A flame is in nobody's way.
static float clearness(device const PackedVertex &p)
{
    return max(float(p.surface[3]) / 255, float(p.normal[3]) / 32767);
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
    out.clearness = clearness(points[id]);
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

static float sunlight(float3 world, float3 normal, constant FrameUniforms &frame, depth2d<float> shadows, bool isStaged)
{
    if (frame.sun.w <= 0) { return 1; }
    // Seen straight on there is no telling a shadow from a dark shape beside it, so they are faint.
    float faint = 0.75 * saturate(log2(max(frame.eye.w, 1.0)) / 6);
    // Sides that face away from the sun are in their own shade.
    return min(
        mix(reaches(world, normal, frame.sunFromWorld, frame.sun, shadows), 1.0, isStaged ? 0.0 : faint),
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
    out.clearness = clearness(points[id]);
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
    float open = 1;
    if (light.dome.w < 0) {
        // While things move there is only time for one look, straight up, and a wide soft edge.
        constexpr sampler nearer(filter::linear, address::clamp_to_edge, compare_func::less_equal);
        float4 p = light.domeFromWorld * float4(world + n * light.dome.w * -6, 1);
        float2 place = float2(p.x, -p.y) * 0.5 + 0.5;
        float sum = 0;
        for (int i = 0; i < 12; ++i) {
            float turn = float(i) * 2.4, far = sqrt((float(i) + 0.5) / 12) * 0.05;
            sum += dome.sample_compare(nearer, place + float2(cos(turn), sin(turn)) * far, saturate(p.z - 0.002));
        }
        open = sum / 12;
        color *= 0.55 + 0.45 * open;
    }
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
    return color + sky * (0.5 + 0.5 * n.y) * (0.3 + 0.7 * open);
}

struct LampShadows {
    depthcube<float> a, b, c, d;
};

static float3 lamplight(float3 world, float3 n, constant Lighting &light, constant Lamp *lamps, LampShadows shadows)
{
    constexpr sampler nearer(filter::linear, compare_func::greater_equal);
    float3 sum = 0;
    for (int i = 0; i < int(light.settings.x); ++i) {
        float3 way = lamps[i].place.xyz - world;
        float r2 = max(dot(way, way), 1e-5);
        float facing = saturate(dot(n, way) / sqrt(r2));
        if (facing <= 0) { continue; }
        if (lamps[i].way.w > 0) { facing *= saturate(-dot(lamps[i].way.xyz, way) / sqrt(r2)); }
        // The distance along whichever of the six ways it is looked at from.
        float3 from = -way - n * sqrt(r2) * -0.012;
        float3 size = abs(from);
        float depth = lamps[i].place.w / max(size.x, max(size.y, size.z)) * 1.004;
        float seen = 1;
        // Only the brightest few throw shadows while things move.
        if (i < int(light.settings.w)) { switch (i) {
        case 0: seen = shadows.a.sample_compare(nearer, from, depth); break;
        case 1: seen = shadows.b.sample_compare(nearer, from, depth); break;
        case 2: seen = shadows.c.sample_compare(nearer, from, depth); break;
        default: seen = shadows.d.sample_compare(nearer, from, depth); break;
        } }
        sum += lamps[i].color.rgb * facing * seen / (r2 + lamps[i].color.w);
    }
    return sum;
}

// What the haze between the eye and a place adds, and how much of the place still shows through it.
static float4 haze(
    float3 eye, float3 way, float far, float2 pixel, constant FrameUniforms &frame, constant Lighting &light, depth2d<float> shadows)
{
    float deep = min(far, light.air.y + light.air.z) - light.air.y;
    if (light.air.x <= 0 || deep <= 0) { return float4(0, 0, 0, 1); }
    float through = exp(-light.air.x * deep);
    // It shines most toward the sun, as it does outside.
    float g = 0.62, along = dot(way, frame.sun.xyz);
    float3 glare = light.sun.rgb * ((1 - g * g) / pow(1 + g * g - 2 * g * along, 1.5) * 0.24 + 0.06);
    float3 even = (light.above.rgb + light.horizon.rgb * 2) * 0.2;
    if (light.settings.y == 0 || frame.sun.w <= 0) { return float4((even + glare * 0.6) * (1 - through), through); }
    // One spot along the way at a time. Many pictures added up show where the sun gets in and where it doesn't.
    float noise = fract(52.9829189 * fract(dot(pixel, float2(0.06711056, 0.00583715))));
    float t = fract(noise + light.air.w) * deep;
    float3 spot = eye + way * (light.air.y + t);
    float lit = reaches(spot, float3(0), frame.sunFromWorld, frame.sun, shadows);
    return float4((even + glare * lit) * (exp(-light.air.x * t) * light.air.x * deep), through);
}

// Keeps bright places from turning flat white.
static float3 tone(float3 c)
{
    float3 over = max(c - 0.6, 0);
    return min(c, 0.6) + 0.4 * (1 - exp(-over / 0.4));
}

// A finished picture is added up first, and toned at the end.
static float3 toned(float3 c, constant Lighting &light) { return light.settings.y > 0 ? min(c, 8.0) : tone(c); }

static void clipToCircle(float2 pixel, float4 circle)
{
    if (circle.z > 0 && distance(pixel, circle.xy) > circle.z) { discard_fragment(); }
}

// The color of something that gives light. Toward the middle it is hotter, the way a flame is.
static float3 glowing(float3 base, float facing)
{
    float most = max(base.r, max(base.g, base.b));
    float3 pure = base / max(most, 0.05);
    return mix(pure * 0.9, pure * 1.15 + sqrt(pure) * 0.4, facing * facing) * mix(0.35, 1.0, saturate(most * 1.6));
}

// Studio light that stays with the viewer, so a form always reads the same way however the
// model is turned.
fragment float4 modelFragment(
    ModelPoint in [[stage_in]], constant FrameUniforms &frame [[buffer(1)]],
    constant Lighting &lighting [[buffer(2)]], constant Lamp *lamps [[buffer(3)]], depth2d<float> shadows [[texture(0)]],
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
    float3 base = in.color;
    float roughness = in.surface.x;
    uint kind = in.made & 63, axis = in.made >> 6 & 3;
    if (kind > 0) {
        float3 p = in.place / exp2((float(in.made >> 8) - 128) / 12), facing = normalize(in.facing);
        float3 wide = fwidth(p);
        // From afar the bricks run together instead of flickering. A finished picture can take more.
        float far = max(wide.x, max(wide.y, wide.z)) * (lighting.settings.y > 0 ? 0.15 : 1);
        float seen = 1 - smoothstep(0.3, 1.3, far), deep = 1 - smoothstep(0.06, 0.45, far);
        Made look = made(kind, p, facing, n.y, axis);
        base *= mix(float3(0.82), look.tint, seen);
        base = mix(base, look.other, look.share * mix(0.5, 1.0, seen));
        roughness += look.rough * seen;
        if (deep > 0) {
            float gap = max(0.02, far * 0.7);
            float3 slope = float3(
                made(kind, p + float3(gap, 0, 0), facing, n.y, axis).height, made(kind, p + float3(0, gap, 0), facing, n.y, axis).height,
                made(kind, p + float3(0, 0, gap), facing, n.y, axis).height) - look.height;
            slope *= deep / gap;
            float3 lean = normalize(facing - (slope - facing * dot(slope, facing))) - facing;
            float4x4 m = frame.worldFromObject;
            n = normalize(n + normalize(m[0].xyz) * lean.x + normalize(m[1].xyz) * lean.y + normalize(m[2].xyz) * lean.z);
        }
    }
    float3 l = isStaged ? frame.sun.xyz : frame.keyLight.xyz;
    float3 h = normalize(l + v);

    float key = saturate((dot(n, l) + 0.15) / 1.15);
    float sky = dot(n, frame.up.xyz) * 0.5 + 0.5;
    float3 fill = mix(float3(0.10, 0.085, 0.08), float3(0.26, 0.30, 0.38), sky);
    // In a place, a sun that stays put throws shadows, to show what stands on what.
    float sun = sunlight(in.world, n, frame, shadows, isStaged);
    key *= mix(0.42, 1.0, sun);
    fill *= mix(0.72, 1.0, sun);
    float3 light = float3(1.0, 0.95, 0.88) * key * 1.05 + fill;
    float3 keyColor = 1;
    if (isStaged) {
        key = saturate(dot(n, l)) * sun;
        keyColor = lighting.sun.rgb;
        light = keyColor * key + skylight(in.world, n, lighting, dome)
            + lamplight(in.world, n, lighting, lamps, { lampA, lampB, lampC, lampD })
            + lighting.above.w * (0.3 + 0.7 * saturate(dot(n, v)));
    }

    roughness = clamp(roughness, 0.08, 1.0);
    float metallic = in.surface.y;
    float shine = exp2(mix(9.0, 2.5, roughness));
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
    // What glows shines rather than being shone on, brightest in its middle.
    if (in.glow > 0) { color = mix(color, glowing(base, facing), in.glow); }
    if (isStaged) {
        float4 air = haze(frame.eye.xyz, -v, distance(frame.eye.xyz, in.world), in.position.xy, frame, lighting, shadows);
        color = toned(color * air.a + air.rgb, lighting);
    }
    // So does a lamp.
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
    // The eye of a flat view is so far back that the same share would be many steps.
    place.z *= 1 + 0.004 / frame.eye.w;
    return place;
}

fragment float4 outlineFragment(float4 position [[position]], constant FrameUniforms &frame [[buffer(1)]])
{
    clipToCircle(position.xy, frame.circle);
    return frame.tint;
}

// MARK: Light in the air

struct HaloPoint {
    float4 position [[position]];
    float2 place;
    float3 color;
};

// A soft glow around each light, facing the viewer.
vertex HaloPoint haloVertex(
    uint id [[vertex_id]], uint which [[instance_id]], constant Lamp *lamps [[buffer(0)]],
    constant FrameUniforms &frame [[buffer(1)]])
{
    constant Lamp &lamp = lamps[which];
    float2 corner = float2(id & 1, id >> 1) * 2 - 1;
    float3 toEye = normalize(frame.eye.xyz - lamp.place.xyz);
    float3 across = normalize(cross(frame.up.xyz, toEye)), upward = cross(toEye, across);
    HaloPoint out;
    out.place = corner;
    out.color = lamp.halo.rgb;
    // A little nearer than the light itself, so what holds it doesn't cut it in half.
    float3 world = lamp.place.xyz + toEye * lamp.halo.w * 0.3 + (across * corner.x + upward * corner.y) * lamp.halo.w;
    out.position = frame.clipFromWorld * float4(world, 1);
    return out;
}

fragment float4 haloFragment(HaloPoint in [[stage_in]], constant FrameUniforms &frame [[buffer(1)]])
{
    clipToCircle(in.position.xy, frame.circle);
    float away = length(in.place), edge = saturate(1 - away);
    return float4(in.color * edge * edge * (0.25 + 0.75 * exp(-away * 7)), 0);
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
    constant Lighting &lighting [[buffer(2)]], constant Lamp *lamps [[buffer(3)]], depth2d<float> shadows [[texture(0)]],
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
        float3 light = lighting.sun.rgb * frame.sun.y * sunlight(in.world, up, frame, shadows, true)
            + skylight(in.world, up, lighting, dome) + lamplight(in.world, up, lighting, lamps, { lampA, lampB, lampC, lampD });
        float3 ground = mix(float3(0.34, 0.33, 0.32), float3(0.5), line * (lighting.settings.y > 0 ? 0 : 0.25));
        // Runs out into the haze where the ground meets the sky.
        float far = saturate(1 - length(in.world.xz) / frame.floor.z);
        float4 air = haze(frame.eye.xyz, -sight, distance(frame.eye.xyz, in.world), in.position.xy, frame, lighting, shadows);
        light += lighting.above.w * 0.7;
        return float4(toned(ground * light * air.a + air.rgb, lighting), smoothstep(0, 0.55, far) * step(0.0, sight.y));
    }
    if (frame.floor.w > 0) {
        // A real floor: a soft surface, and no mirror line, since a room has no middle.
        float ground = 0.55 * fade;
        float3 surface = mix(float3(0.075, 0.08, 0.10), float3(0.30, 0.33, 0.40), line * 0.5);
        float shade = (1 - sunlight(in.world, float3(0, 1, 0), frame, shadows, false)) * saturate(sight.y * 4);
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
    constant Lighting &lighting [[buffer(2)]], depth2d<float> shadows [[texture(0)]])
{
    clipToCircle(in.position.xy, frame.circle);
    if (lighting.sun.w > 0 && lighting.settings.z == 0) {
        float3 way = normalize(
            lighting.corner.xyz + lighting.across.xyz * in.place.x + lighting.upward.xyz * in.place.y);
        float near = saturate(dot(way, frame.sun.xyz));
        float3 color = skyColor(way, lighting)
            + lighting.sun.rgb * (pow(near, 900.0) * 3 + pow(near, 12.0) * 0.10) * step(0.0, way.y);
        float4 air = haze(frame.eye.xyz, way, 1e9, in.position.xy, frame, lighting, shadows);
        return float4(toned(color * air.a + air.rgb, lighting), 1);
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

// - settings.x: what to multiply by, y: how much of it shows over what is there.
fragment float4 copyFragment(
    ScreenPoint in [[stage_in]], texture2d<float> sum [[texture(0)]], constant float2 &settings [[buffer(0)]])
{
    // Half a step of noise, so that a smooth sky has no bands.
    float noise = fract(52.9829189 * fract(dot(in.position.xy, float2(0.06711056, 0.00583715)))) - 0.5;
    float3 color = tone(max(sum.read(uint2(in.position.xy)).rgb * settings.x, 0));
    // The same step at every brightness, as it is stored.
    return float4(pow(max(pow(color, 1 / 2.2) + noise / 255, 0), 2.2), settings.y);
}
