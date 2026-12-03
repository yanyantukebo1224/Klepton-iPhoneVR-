#include <metal_stdlib>
using namespace metal;

struct StereoUniforms {
    float4x4 inverseViewProjection;
    float4 cameraPosition;
    uint4 flags; // x = guest eye texture available, y = flip texture vertically
};

struct StereoVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex StereoVertexOut stereoVertex(uint vertexID [[vertex_id]]) {
    constexpr float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    StereoVertexOut out;
    float2 p = positions[vertexID];
    out.position = float4(p, 0.0, 1.0);
    out.uv = p * 0.5 + 0.5;
    return out;
}

fragment float4 stereoFragment(
    StereoVertexOut in [[stage_in]],
    constant StereoUniforms& uniforms [[buffer(0)]],
    texture2d<float> eyeTexture [[texture(0)]],
    sampler eyeSampler [[sampler(0)]]
) {
    if (uniforms.flags.x != 0) {
        float2 uv = in.uv;
        if (uniforms.flags.y != 0) uv.y = 1.0 - uv.y;
        return eyeTexture.sample(eyeSampler, uv);
    }

    float4 farPointH = uniforms.inverseViewProjection * float4(in.uv * 2.0 - 1.0, 1.0, 1.0);
    float3 farPoint = farPointH.xyz / max(abs(farPointH.w), 1e-5) * sign(farPointH.w);
    float3 origin = uniforms.cameraPosition.xyz;
    float3 ray = normalize(farPoint - origin);

    float skyBlend = saturate(ray.y * 0.5 + 0.5);
    float3 color = mix(float3(0.018, 0.026, 0.055), float3(0.10, 0.18, 0.31), skyBlend);

    // Fallback environment used until a guest projection layer is submitted.
    const float floorY = -1.5;
    if (ray.y < -0.015) {
        float distance = (floorY - origin.y) / ray.y;
        if (distance > 0.0 && distance < 80.0) {
            float3 world = origin + ray * distance;
            float2 grid = abs(fract(world.xz) - 0.5);
            float line = 1.0 - smoothstep(0.0, 0.018, min(grid.x, grid.y));
            float2 majorGrid = abs(fract(world.xz * 0.1) - 0.5);
            float majorLine = 1.0 - smoothstep(0.0, 0.012, min(majorGrid.x, majorGrid.y));
            float fade = 1.0 - smoothstep(8.0, 45.0, distance);
            float3 floorColor = float3(0.035, 0.075, 0.105);
            floorColor += line * float3(0.035, 0.11, 0.15);
            floorColor += majorLine * float3(0.04, 0.13, 0.18);
            color = mix(color, floorColor, fade);
        }
    }
    return float4(color, 1.0);
}
