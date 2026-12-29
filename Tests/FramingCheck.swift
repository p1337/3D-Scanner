import Foundation

func testProjectFit() {
    for size in [V(5.2,2.7,3.6),V(14.6,2.4,4.0),V(3.2,2.5,8.4),V(2.3,1.9,2.1),V(0.7,1.9,0.5),V(2.2,2.2,0.05)] {
        let bounds=Bounds(low:.zero,high:size)
        var points=[Point]()
        for x in 0...40 {for y in 0...16 {for z in 0...20 {
            let at=V(Float(x)/40,Float(y)/16,Float(z)/20)*size
            points.append(Point(p:at,rgb:.zero))
        }}}
        for screen:(Float,Float) in [(375,667),(393,852),(440,956)] {
            let fit=ProjectFit.choose(points:points,bounds:bounds,width:screen.0,height:screen.1)!
            let a=fit.right,b=fit.up,c=fit.back
            let cross=V(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x)
            precondition(abs((a*a).sum()-1)<0.00001 && abs((b*b).sum()-1)<0.00001)
            precondition(abs((c*c).sum()-1)<0.00001 && abs((a*b).sum())<0.00001)
            precondition(((cross-c)*(cross-c)).sum()<0.000001 && b.y>0)
            var projected=Bounds()
            for item in points {
                let v=item.p-fit.eye
                let depth = -(v*fit.back).sum()
                let p=V((v*fit.right).sum()/depth/fit.tanX,(v*fit.up).sum()/depth/fit.tanY,0)
                precondition(depth>0 && abs(p.x)<1.001 && abs(p.y)<1.001)
                projected.add(p)
            }
            let span=projected.high-projected.low
            precondition(max(span.x,span.y)>1.85)
            if size.x>10 || size.z>8 {
                precondition(fit.back.y>0.62 && span.y>1.0)
                print("Projected corridor",size,screen,span.x/2,span.y/2)
            } else if size.y>size.x {
                precondition(abs(fit.back.x)<0.001 && fit.back.y<0.24)
            }
        }
    }
}
