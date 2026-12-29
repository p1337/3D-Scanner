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
                               constant OrbitCamera& camera [[buffer(1)]],
                               constant float4& tile [[buffer(2)]]) {
    const bool photo=camera.up.w>0.5f;
    device const float* p=data+index*(photo?8:10);
    const float3 relative=float3(p[0],p[1],p[2])-camera.eye.xyz;
    const float3 normal=float3(p[3],p[4],p[5]);
    const float3 x=camera.right.xyz,y=camera.up.xyz,z=camera.forward.xyz;
    float depth=dot(relative,z);
    OrbitVertex out;
    out.position=float4(camera.right.w*dot(relative,x),camera.right.w*camera.eye.w*dot(relative,y),
                        depth-camera.forward.w,depth);
    out.position.xy=out.position.xy*tile.xy+tile.zw*out.position.w;
    out.normal=float3(dot(normal,x),dot(normal,y),-dot(normal,z));
    out.photograph=photo?1.0f:0.0f;
    out.uv=photo?float2(p[6],1.0f-p[7]):float2(0);
    out.color=photo?float3(1):float3(p[6],p[7],p[8]);
    return out;
}

fragment float4 orbitFragment(OrbitVertex in [[stage_in]],texture2d<float> image [[texture(0)]],
                              constant float& fade [[buffer(0)]]) {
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
    const float3 lit=saturate(color*sqrt(intensity));
    // Camera-space normals keep their direction through the shot. Use the
    // same light as the scan view, without touching the actual UV atlas.
    const float3 slopes=saturate(float3(.48f+.46f*n.x,.47f+.44f*n.y,.53f+.47f*n.z));
    const float3 shaded=slopes*(.7f+.31f*key);
    return float4(mix(lit,shaded,saturate(fade)),1.0f);
}

struct StudioLabel {
    float4 position [[position]];
    float2 uv;
};

vertex StudioLabel studioLabelVertex(uint i [[vertex_id]],constant float2& size [[buffer(0)]],
                                     constant float4& tile [[buffer(2)]]) {
    const float2 uv=float2(float(i&1u),float(i>>1u));
    const float side=min(size.x,size.y);
    const float2 box=float2(.232f,.0435f)*side;
    const float2 origin=size-box-float2(.038f,.032f)*side;
    const float2 xy=(origin+box*uv)/size;
    const float2 clip=float2(xy.x*2.f-1.f,1.f-xy.y*2.f);
    return {float4(clip*tile.xy+tile.zw,0.f,1.f),uv};
}

fragment float4 studioLabelFragment(StudioLabel in [[stage_in]],texture2d<float> mark [[texture(0)]]) {
    constexpr sampler pixel(filter::linear, address::clamp_to_edge);
    float text=mark.sample(pixel,in.uv).r;
    float2 q=abs(in.uv-.5f)*float2(512.f,96.f)-float2(233.f,25.f);
    float d=length(max(q,float2(0)))-22.f;
    float a=1.f-smoothstep(-1.5f,1.5f,d);
    return float4(mix(float3(.035f),float3(1.f),text),a*mix(.45f,.97f,text));
}
