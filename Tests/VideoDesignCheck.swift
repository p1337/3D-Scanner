import Foundation
private func xyz(_ v:SIMD4<Float>) -> V {V(v.x,v.y,v.z)}
private func normFilm(_ v:V)->Float {sqrt((v*v).sum())}
private func checkFit(_ plan:FilmPlan) {
    let a=plan.sample(0).camera,b=plan.sample(1).camera
    precondition(normFilm(xyz(a.eye)-xyz(b.eye))<0.0002)
    for i in 0...80 {
        let v=plan.sample(Double(i)/80).camera
        precondition(v.attitude.valid && v.eye.w==plan.aspect)
        for corner in 0..<8 {
            let at=V(Float(corner&1),Float((corner>>1)&1),Float(corner>>2))
            let p=plan.bounds.low+plan.span*at-xyz(v.eye)
            let z=(p*xyz(v.forward)).sum()
            let x=(p*xyz(v.right)).sum()*v.right.w/z
            let y=(p*xyz(v.up)).sum()*v.right.w*v.eye.w/z
            precondition(z>v.forward.w && abs(x)<0.89 && abs(y)<0.89,"\(plan.edit.shape) \(plan.edit.tilt) \(x) \(y) \(z)")
        }
    }
}
@main
struct CheckFilm {
    static func main() throws {
        try testCameraPath()
        let b=Bounds(low:V(-2.2,-1,-1.7),high:V(3,2,2))
        var s=FilmSettings()
        for shape in FilmShape.allCases {
            s.shape=shape
            for q in FilmQuality.allCases {
                s.quality=q
                let h=s.size
                precondition(h.width<=3840 && h.height<=3840 && h.width%2==0 && h.height%2==0)
                let p=shape.previewSize
                precondition(h.width*p.height==p.width*h.height)
            }
            s.bounce=true
            s.loops=3
            s.normalFade=true
            for span in [V(0.1,1.8,0.2),V(11,2.1,8.5),V(0.02,0.12,0.3),V(0.05,0.02,17),V(12,0.3,1)] {
                for f:Float in [25,50,71,110] {
                    for tilt:Float in [-75,-26,0,45,79] {
                        s.tilt=tilt;s.field=f
                        let origin=V(0.7,-0.5,-1)
                        checkFit(FilmPlan(edit:s,bounds:Bounds(low:origin,high:origin+span),pitch:0.005,origin:origin))
                    }
                }
            }
        }
        print("259,200 projected corners in 4 aspect ratios, 4 lens angles and 5 tilts. 720, HD, 4K aspect checks OK")
        s.choose(.arc)
        s.sweep=86
        var plan=FilmPlan(edit:s,bounds:b,pitch:0.01,origin:.zero)
        let left=plan.sample(0).camera.attitude.right,right=plan.sample(0.5).camera.attitude.right
        precondition(abs(acos((left*right).sum())*180/Float.pi-86)<0.001)
        precondition(plan.sample(0)==plan.sample(1))
        s.choose(.panorama)
        plan=FilmPlan(edit:s,bounds:b,pitch:0.01,origin:V(0.4,1.2,0.05))
        for i in 0...600 {
            let pose=plan.sample(Double(i)/600).camera
            precondition(pose.attitude.valid && pose.attitude.origin==plan.origin)
        }
        s.choose(.orbit)
        plan=FilmPlan(edit:s,bounds:b,pitch:0.01,origin:.zero)
        let poses=(0...60).map {plan.sample(Double($0)/60).camera.attitude}
        let route=SavedFlight(name:"Fahrt",samples:poses,lens:(0...60).map{1+Float($0)/60})
        let custom=try DirectorPath(route)
        precondition(custom.distance>5 && abs(custom.magnification(0.425)-1.425)<0.00001)
        var malformed=route
        malformed.lens=[.infinity]
        precondition(!malformed.valid)
        malformed.lens=Array(repeating: -0.5,count:poses.count)
        precondition(!malformed.valid)
        for travel in [true,false] {
            for reverse in [true,false] {
                for loops in 1...8 {
                    s.choose(.path)
                    s.returnTrip=travel;s.reverse=reverse;s.loops=loops
                    precondition(s.pathFraction(s.endpoint(false))<0.00001)
                    precondition(s.pathFraction(s.endpoint(true))>0.99999)
                }
            }
        }
        s.choose(.path)
        s.returnTrip=true;s.reverse=true;s.trim=FilmRange(start:0.1,end:0.65)
        plan=FilmPlan(edit:s,bounds:b,pitch:0.01,origin:.zero,custom:custom)
        for i in 0...600 {
            let u=Double(i)/600
            let a=plan.sample(u).camera,b=plan.sample(1-u).camera
            precondition(a.attitude.valid && normFilm(xyz(a.eye)-xyz(b.eye))<0.00001)
            let expected=plan.edit.pathFraction(u)
            precondition(expected>=0.1 && expected<=0.650001)
        }
        precondition(normFilm(plan.sample(0).camera.attitude.origin-poses[39].origin)<0.0001)
        precondition(normFilm(plan.sample(0.5).camera.attitude.origin-poses[6].origin)<0.0001)
        var corrupted=route
        corrupted.samples[0].right.y=42
        precondition(!corrupted.valid && (try? DirectorPath(corrupted))==nil)
        let data=[Point(p:b.low,rgb:.zero),Point(p:b.high,rgb:.zero)]
        var source=Project(name:"Kamera",extent:b,crop:b,count:data.count)
        try source.save(data)
        let fm=FileManager.default
        defer {try? fm.removeItem(at:source.folder)}
        source.crop.low.y=0
        let stored=try source.storingFlights([route])
        precondition(stored.crop.low.y==b.low.y)
        let url=source.folder.appendingPathComponent("route.raumscan")
        try ProjectBackup.write(stored,to:url)
        let copy=try ProjectBackup.readArchive(url)
        defer {try? fm.removeItem(at:copy.folder)}
        precondition(copy.flights==[route])
        let updated=try copy.storingFlights([])
        precondition(updated.flights==nil)
        print("86 degree arc, panorama fixed centre, smooth and reversed selected path, independent persistence and restore OK")
    }
}
