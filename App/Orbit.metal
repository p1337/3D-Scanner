#include <metal_stdlib>
using namespace metal;

struct OrbitCamera { float4 right,up,forward,eye; };
struct OrbitVertex {
    float4 position [[position]];
    float3 normal;
    float3 color;
    float2 uv;
    float photograph [[flat]];
};
vertex OrbitVertex orbitVertex(uint index [[vertex_id]],
                               device const float *data [[buffer(0)]],
                               constant OrbitCamera& camera [[buffer(1)]]) {
    const bool photo=camera.up.w>0.5f;
    device const float* p=data+index*(photo?8:10);
    const float3 relative=float3(p[0],p[1],p[2])-camera.eye.xyz;
    const float3 normal=float3(p[3],p[4],p[5]);
    const float3 x=camera.right.xyz,y=camera.up.xyz,z=camera.forward.xyz;
    float depth=dot(relative,z);
    OrbitVertex out;
    out.position=float4(camera.right.w*dot(relative,x),camera.right.w*camera.eye.w*dot(relative,y),
                        depth-camera.forward.w,depth);
    out.normal=float3(dot(normal,x),dot(normal,y),-dot(normal,z));
    out.photograph=photo?1.0f:0.0f;
    out.uv=photo?float2(p[6],1.0f-p[7]):float2(0);
    out.color=photo?float3(1):float3(p[6],p[7],p[8]);
    return out;
}

fragment float4 orbitFragment(OrbitVertex in [[stage_in]],texture2d<float> image [[texture(0)]]) {
    constexpr sampler pixel(filter::linear, address::clamp_to_edge);
    float3 color=in.photograph>0.5f?image.sample(pixel,in.uv).rgb:in.color;
    float3 n=in.normal*rsqrt(max(dot(in.normal,in.normal),0.000001f));
    if(n.z<0)n=-n;
    const float key=max(0.0f,dot(n,normalize(float3(-.38f,.56f,.90f))));
    const float rim=pow(saturate(1-n.z),3.f);
    // Both the interpolation input and BGRA writer are sRGB-encoded. Apply a
    // mild radiometric light correction without applying a second gamma curve.
    const float strength=in.photograph>0.5f?.32f:1.f;
    float intensity=mix(1.f,.68f+.46f*key+.1f*rim,strength);
    return float4(saturate(color*sqrt(intensity)),1.0f);
}
