import Foundation

/// One deterministic camera per movie frame. The right axis is level, the
/// vertical FOV is fixed and one orbit fits the whole swept bounding cylinder.
struct Orbit {
    struct Camera: Equatable {
        var right: SIMD4<Float>
        var up: SIMD4<Float>
        var forward: SIMD4<Float>
        var eye: SIMD4<Float>
    }

    let center: V
    let distance: Float
    private let focal: Float = 1/tan(21*Float.pi/180)

    init(bounds: Bounds,pitch: Float) {
        center = bounds.center
        let span = (bounds.high-bounds.low)*0.5
        let halfHeight = span.y+2*pitch
        let radius = hypot(span.x,span.z)+2*pitch
        let fy = focal/0.885
        var d: Float = 0.04
        for i in 0...64 {
            let tilt = Float(i)*0.25/64
            let a = sin(tilt), b = cos(tilt)
            d = max(d,radius*sqrt(b*b+fy*fy)+halfHeight*a)
            d = max(d,halfHeight*abs(a+fy*b)+radius*abs(b-fy*a))
            d = max(d,halfHeight*abs(a-fy*b)+radius*abs(b+fy*a))
        }
        distance = d*1.003
    }

    func camera(fraction: Float,textured: Bool) -> Camera {
        let angle = fraction*Float.pi*2
        let tilt = Float(0.16)+0.085*sin(angle*2)
        let a = sin(angle), b = cos(angle), c = sin(tilt), d = cos(tilt)
        let back = V(a*d,c,b*d)
        return Camera(right:SIMD4(b,0,-a,focal),up:SIMD4(-a*c,d,-b*c,textured ? 1:0),
                      forward:SIMD4(-back,distance*0.012),eye:SIMD4(center+back*distance,1))
    }
}
