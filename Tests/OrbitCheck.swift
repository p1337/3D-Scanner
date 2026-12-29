import Foundation

func testOrbit() {
    func xyz(_ v: SIMD4<Float>) -> V { V(v.x,v.y,v.z) }
    func dot(_ a: V,_ b: V) -> Float { (a*b).sum() }
    let dimensions = [V(0.3,1.8,0.5),V(12,2.1,8.5),V(0.012,0.022,0.007),V(0.01,0.02,6),V(4,0.01,0.1)]
    precondition(MemoryLayout<Orbit.Camera>.stride==64)
    for span in dimensions {
        let start = V(1.3,-1.7,-2.8)
        let bounds = Bounds(low:start,high:start+span)
        let orbit = Orbit(bounds:bounds,pitch:0.001)
        var prior: V?
        for n in 0...240 {
            let frame = orbit.camera(fraction:Float(n)/240,textured:false)
            let right = xyz(frame.right), up = xyz(frame.up), forward = xyz(frame.forward), eye = xyz(frame.eye)
            precondition(abs(dot(up,forward))<0.0001 && abs(dot(right,up))<0.0001 && right.y==0)
            precondition(abs(dot(forward,forward)-1)<0.0001)
            if let prior {
                let d = dot(eye-prior,eye-prior).squareRoot()/orbit.distance
                precondition(d>0.024 && d<0.028)
            }
            prior = eye
            for i in 0..<8 {
                let p = start+span*V(Float(i&1),Float((i>>1)&1),Float((i>>2)&1))-eye
                let z = dot(p,forward)
                precondition(z>frame.forward.w)
                precondition(abs(dot(p,right)*frame.right.w/z)<0.89)
                precondition(abs(dot(p,up)*frame.right.w/z)<0.89)
            }
        }
        let diff = xyz(orbit.camera(fraction:0,textured:false).eye)-prior!
        precondition(dot(diff,diff)<0.000001)
    }
    print("Fixed-horizon orbit contains all bounding box corners for 5 aspect ratios and 240 frames")
}
