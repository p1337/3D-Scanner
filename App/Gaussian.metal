#include <metal_stdlib>
using namespace metal;

struct Gaussian {
    float4 positionAlpha;
    float4 sigma;
    float4 rotation;
    float4 color;
};
struct ViewParameters {
    float4 right;
    float4 up;
    float4 forward;
    float4 eye;
    float4 surface; // width, height, focal length in pixels, radius factor
};
struct Footprint {
    float4 position [[position]];
    float2 local;
    half4 color;
};
inline float3 spin(float4 q,float3 v) {
    return v+2.0f*cross(q.xyz,cross(q.xyz,v)+q.w*v);
}

vertex Footprint gaussianVertex(uint vertexID [[vertex_id]],uint instanceID [[instance_id]],
                                 const device Gaussian *values [[buffer(0)]],
                                 const device uint *order [[buffer(1)]],
                                 constant ViewParameters &camera [[buffer(2)]]) {
    const float2 square[6]={{-1,-1},{1,-1},{1,1},{-1,-1},{1,1},{-1,1}};
    const Gaussian g=values[order[instanceID]];
    const float3 p=g.positionAlpha.xyz-camera.eye.xyz;
    const float3 right=camera.right.xyz, up=camera.up.xyz, forward=camera.forward.xyz;
    const float z=dot(p,forward);
    Footprint out;
    out.local=square[vertexID]*3.0f;
    out.color=half4(half3(g.color.rgb),half(g.positionAlpha.w));
    if(z<0.004f) {
        out.position=float4(2,2,2,1);
        return out;
    }
    const float2 screen=float2(dot(right,p),dot(up,p))/z;
    const float focal=camera.surface.z;
    const float3 jx=(right-forward*screen.x)*(focal/z);
    const float3 jy=(up-forward*screen.y)*(focal/z);
    const float3 s=g.sigma.xyz*camera.surface.w;
    const float3 a=spin(g.rotation,float3(s.x,0,0));
    const float3 b=spin(g.rotation,float3(0,s.y,0));
    const float3 c=spin(g.rotation,float3(0,0,s.z));
    const float3 u=float3(dot(jx,a),dot(jx,b),dot(jx,c));
    const float3 v=float3(dot(jy,a),dot(jy,b),dot(jy,c));
    // Cholesky factor of the ellipse covariance. The constant term keeps
    // sub-pixel gaussians visible while moving farther from the model.
    const float l00=sqrt(dot(u,u)+0.24f);
    const float l10=dot(u,v)/l00;
    const float l11=sqrt(max(0.01f,dot(v,v)+0.24f-l10*l10));
    const float2 shift=float2(l00*out.local.x,l10*out.local.x+l11*out.local.y);
    const float factor=min(1.f,200.f/max(l00,max(abs(l10),l11)));
    const float2 ndc=(screen*focal+shift*factor)*2.f/camera.surface.xy;
    out.position=float4(ndc,0.5f,1.f);
    return out;
}

fragment half4 gaussianFragment(Footprint in [[stage_in]]) {
    float radius=dot(in.local,in.local);
    if(radius>9.f) discard_fragment();
    half opacity=in.color.a*half(exp(-0.5f*radius));
    return half4(in.color.rgb*opacity,opacity);
}
