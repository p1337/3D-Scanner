#include <metal_stdlib>
using namespace metal;

// ABI shared with ProjectionParameters in Projection.swift.
struct ProjectionParameters {
    float4x4 toScan;
    float4x4 toMask;
    float4 intrinsics;
    float4 maskIntrinsics;
    float4 targetRadius;
    uint4 sampling;
    float4 limits;
};
struct Sample { packed_float3 p; uint rgb; };

// Each thread owns a depth pixel. Color is registered in the native (unrotated)
// ARKit camera coordinates. Depth is axial. The 5 m limit is radial.
kernel void projectDepth(
    texture2d<float, access::read> depth [[texture(0)]],
    texture2d<uint, access::read> confidence [[texture(1)]],
    texture2d<float, access::read> yPlane [[texture(2)]],
    texture2d<float, access::read> cbcr [[texture(3)]],
    constant ProjectionParameters &u [[buffer(0)]],
    device Sample *output [[buffer(1)]],
    device const uchar *mask [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint2 pixel = gid*u.sampling.x;
    uint2 size(depth.get_width(),depth.get_height());
    if(any(pixel>=size)) return;
    uint index=gid.y*u.sampling.y+gid.x;
    output[index].rgb=0;
    float z=depth.read(pixel).x;
    if(!(z>=0.2f && z<=5.0f) || confidence.read(pixel).x<uint(u.limits.y)) return;
    uint2 cameraSize(yPlane.get_width(),yPlane.get_height());
    float2 uv=(float2(pixel)+0.5f)/float2(size);
    float2 ray=(uv-u.intrinsics.zw)/u.intrinsics.xy;
    float3 q=float3(ray.x,-ray.y,-1.0f)*z;
    if(dot(q,q)>u.limits.x) return;
    float3 p=(u.toScan*float4(q,1)).xyz;
    float3 delta=p-u.targetRadius.xyz;
    if(u.targetRadius.w>0 && dot(delta,delta)>u.targetRadius.w) return;
    if(u.sampling.z>0) {
        float3 v=(u.toMask*float4(p,1)).xyz;
        if(v.z>=-0.01f) return;
        float2 t=float2(v.x,-v.y)/(-v.z)*u.maskIntrinsics.xy+u.maskIntrinsics.zw;
        if(any(t<0) || any(t>=1)) return;
        uint2 m=min(uint2(t*float2(u.sampling.zw)),u.sampling.zw-1);
        if(mask[m.y*u.sampling.z+m.x]==0) return;
    }
    uint2 coord=min(uint2(uv*float2(cameraSize)),cameraSize-1);
    float y=yPlane.read(coord).r*255.0f;
    float2 c=cbcr.read(coord/2).rg*255.0f-128.0f;
    float3 rgb=y+float3(1.402f*c.y,-0.344136f*c.x-0.714136f*c.y,1.772f*c.x);
    uint3 b=uint3(clamp(round(rgb),0.0f,255.0f));
    output[index].p=packed_float3(p);
    output[index].rgb=0x01000000u|(b.z<<16)|(b.y<<8)|b.x;
}
