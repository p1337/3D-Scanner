import Foundation

enum FilmMotion:String,CaseIterable {
    case orbit="360°",arc="Bogen",panorama="Panorama",path="Pfad"
}
enum FilmQuality:String,CaseIterable {
    case standard="Normal",hd="HD",uhd="4K"
    var shortSide:Int {
        switch self {case .standard:return 720;case .hd:return 1080;case .uhd:return 2160}
    }
}
extension FilmShape {
    func dimensions(_ quality:FilmQuality) -> (width:Int,height:Int) {
        let n=quality.shortSide
        return (width*n/1080,height*n/1080)
    }
    /// The editor never allocates a 4K writer or its scratch buffers while
    /// dragging. The exact aspect and camera are reused at output resolution.
    var previewSize:(width:Int,height:Int) {
        let n=self == .wide || self == .portrait ? 432:576
        return (width*n/1080,height*n/1080)
    }
}

struct FilmLook:Equatable {
    var background=V(0.041,0.06,0.081)
    var normalAmount:Float=0
    var stamp=false
}
struct FilmSample:Equatable {
    var camera:Orbit.Camera
    var look:FilmLook
}

private func xyz(_ point:SIMD4<Float>) -> V {V(point.x,point.y,point.z)}
extension Orbit.Camera {
    var attitude:ScanAxes {
        ScanAxes(right:xyz(right),up:xyz(up),back: -xyz(forward),origin:xyz(eye))
    }
}

/// A custom shot is sampled at a fixed cadence while the user moves through
/// the model. Paths never feed back into tracking, measurements or depth fusion.
struct DirectorPath {
    private let samples:[ScanAxes]
    private let lens:[Float]?
    let distance:Float
    var count:Int {samples.count}
    init(_ track:SavedFlight) throws {
        guard track.valid else {throw RecordIssue.corrupt}
        samples=track.samples
        lens=track.lens
        var distance:Float=0
        for i in 1..<samples.count {
            let d=samples[i].origin-samples[i-1].origin
            distance+=sqrt((d*d).sum())
        }
        self.distance=distance
    }
    func magnification(_ value:Double) -> Float {
        guard let lens else {return 1}
        let time=Float(min(1,max(0,value)))*Float(lens.count-1)
        let i=min(Int(time),lens.count-2)
        return lens[i]+(lens[i+1]-lens[i])*(time-Float(i))
    }
    func camera(_ value:Double,smooth:Bool) -> ScanAxes {
        let time=Float(min(1,max(0,value)))*Float(samples.count-1)
        let i=min(Int(time),samples.count-2)
        let t=time-Float(i)
        let a=samples[max(0,i-1)],b=samples[i],c=samples[i+1],d=samples[min(samples.count-1,i+2)]
        let position:V
        if smooth {
            // Monotone cubic Hermite per axis. In particular, pausing at a
            // keyframe cannot send the camera through a wall by overshoot.
            func tangent(_ u:V,_ v:V) -> V {
                var out=V.zero
                for j in 0..<3 where u[j]*v[j]>0 {out[j]=2*u[j]*v[j]/(u[j]+v[j])}
                return out
            }
            let start=tangent(b.origin-a.origin,c.origin-b.origin)
            let end=tangent(c.origin-b.origin,d.origin-c.origin)
            let u=1-t
            let base=b.origin+(c.origin-b.origin)*(t*t*(3-2*t))
            position=base+start*(u*u*t)-end*(t*t*u)
        } else {position=b.origin+(c.origin-b.origin)*t}
        func rot(_ p:ScanAxes)->FilmRotation {FilmRotation(x:p.right,y:p.up,z:p.back)}
        let from=rot(b),to=rot(c)
        var r=from.turn(to,t)
        if smooth {
            let s=i==0 ? from:from.turn(rot(a).turn(to,0.5),0.25)
            let e=i+2==samples.count ? to:to.turn(from.turn(rot(d),0.5),0.25)
            r=s.turn(e,t)
        }
        return ScanAxes(right:r.rotate(V(1,0,0)),up:r.rotate(V(0,1,0)),back:r.rotate(V(0,0,1)),origin:position)
    }
}

enum FlightError:LocalizedError {
    case full,unchanged
    var errorDescription:String? {
        switch self {
        case .full:return "Für eine weitere Fahrt bitte zuerst einen eigenen Pfad löschen."
        case .unchanged:return "Bewege oder drehe die Kamera während der Aufnahme."
        }
    }
}
extension Project {
    func storingFlights(_ routes:[SavedFlight]) throws -> Project {
        guard routes.count<=8,routes.reduce(0,{$0+$1.samples.count})<=2400 else {throw FlightError.full}
        guard routes.allSatisfy(\.valid),Set(routes.map(\.id)).count==routes.count else {throw RecordIssue.corrupt}
        // Store only the changed routes. An unsaved crop in the editor must
        // not become permanent merely because a camera path was recorded.
        let url=folder.appendingPathComponent("project.json")
        var saved=try JSONDecoder().decode(Project.self,from:Data(contentsOf:url))
        guard saved.id==id,saved.scanAxes==scanAxes,saved.scaleFromSensor==scaleFromSensor else {throw RecordIssue.corrupt}
        saved.flights=routes.isEmpty ? nil:routes
        let payload=try JSONEncoder().encode(saved)
        guard payload.count<=1_048_576 else {throw FlightError.full}
        try payload.write(to:url,options:.atomic)
        return saved
    }
}

struct FilmSettings {
    var motion:FilmMotion = .orbit
    var shape:FilmShape = .wide
    var quality:FilmQuality = .hd
    var duration=10
    var loops=1
    var reverse=false
    var returnTrip=true
    var bounce=false
    var smooth=true
    var normalFade=false
    var stamp=false
    var background=V(0.041,0.06,0.081)
    var field:Float=50
    var start:Float=25
    var tilt:Float=18
    var sweep:Float=90
    var zoom:Float=1
    var framing=V.zero
    var trim=FilmRange()
    var frames:Int {duration*30}
    var size:(width:Int,height:Int) {shape.dimensions(quality)}
    var estimatedBytes:Int {Int(Self.bitRate(width:size.width,height:size.height)/8)*duration}
    static func bitRate(width:Int,height:Int) -> Int {
        let n=width*height
        if n>4_500_000 {return n>=7_000_000 ? 50_000_000:33_000_000}
        return n>1_350_000 ? 12_000_000:8_000_000
    }

    mutating func choose(_ mode:FilmMotion) {
        motion=mode
        trim=FilmRange()
        start=mode == .panorama ? 0:25
        tilt=mode == .panorama ? 0:18
        field=mode == .panorama ? 80:mode == .path ? 60:50
        reverse=false
        returnTrip=mode == .arc
        bounce=false
        framing = .zero
        zoom=1
        loops=1
    }
    func cycle(_ t:Double) -> Double {
        let x=min(1,max(0,t))*Double(max(1,loops))
        return t>=1 ? 1:x-floor(x)
    }
    func phase(_ t:Double) -> Double {
        var f=cycle(t)
        if returnTrip && (motion == .path || motion == .arc) {
            f=(1-cos(f*2*Double.pi))*0.5
        } else if motion == .arc {
            f=f*f*(3-2*f)
        }
        return reverse ? 1-f:f
    }
    /// Place the endpoint precisely even in a reversed shot or several loops.
    func endpoint(_ end:Bool) -> Double {
        guard end != reverse else {return 0}
        return returnTrip ? 0.5/Double(max(1,loops)):1
    }
    func pathFraction(_ t:Double) -> Double {trim.position(phase(t))}
    var isSeamless:Bool {motion == .orbit || motion == .panorama || returnTrip}

    func look(_ t:Double) -> FilmLook {
        // Fade to the shaded normal display and back at the loop boundary.
        let strength=normalFade ? 0.96*min(1,Float(1-cos(cycle(t)*2*Double.pi))):0
        return FilmLook(background:background,normalAmount:strength,stamp:stamp)
    }
}

/// A frozen rendering recipe. The preview, thumbnail and movie all evaluate
/// the same camera at the same time fraction, independently of screen size.
struct FilmPlan {
    let edit:FilmSettings
    let bounds:Bounds
    let pitch:Float
    let origin:V
    var path:CameraPath?
    var custom:DirectorPath?

    var aspect:Float {edit.shape.aspect}
    var focal:Float {1/tan(min(120,max(20,edit.field))*Float.pi/360)/max(1,aspect)}
    var span:V {bounds.high-bounds.low}
    var diagonal:Float {max(0.01,sqrt((span*span).sum()))}
    var center:V {bounds.center+span*edit.framing}
    var panoramaOrigin:V {
        let p=bounds.contains(origin) ? origin:bounds.center
        return p+span*edit.framing
    }
    func pose(_ a:Float,_ degrees:Float) -> ScanAxes {
        let angle=a*Float.pi/180,tilt=degrees*Float.pi/180
        let x=sin(angle),z=cos(angle),c=cos(tilt),s=sin(tilt)
        return ScanAxes(right:V(z,0,-x),up:V(-x*s,c,-z*s),back:V(x*c,s,z*c))
    }

    // Exact swept-cylinder support at this pitch. Both the portrait and
    // landscape projections contain every corner at the fitted distance.
    func orbitDistance(_ up:V) -> Float {
        let h=span.y/2+pitch*2
        let r=hypot(span.x,span.z)/2+pitch*2
        let s=sqrt(max(0,1-up.y*up.y)),c=up.y
        let fx=focal/0.885,fy=fx*aspect
        let x=r*sqrt(c*c+fx*fx)+h*s
        let y=h*abs(s+fy*c)+r*abs(c-fy*s)
        let z=h*abs(s-fy*c)+r*abs(c+fy*s)
        return max(0.024,max(x,y,z))*1.002
    }

    func project(_ axes:ScanAxes,lens:Float?=nil) -> Orbit.Camera {
        let near=max(0.00015,min(0.012,diagonal*0.0015))
        return Orbit.Camera(right:SIMD4(axes.right,lens ?? focal),up:SIMD4(axes.up,0),
                            forward:SIMD4(-axes.back,near),eye:SIMD4(axes.origin,aspect))
    }
    func sample(_ t:Double) -> FilmSample {
        let f=Float(edit.phase(t))
        let breathe:Float=edit.bounce ? 1+0.09*(1-cos(2*Float.pi*Float(edit.cycle(t)))):1
        let zoom=max(0.35,min(5,edit.zoom))/breathe
        let camera:Orbit.Camera
        switch edit.motion {
        case .orbit,.arc:
            let turn=edit.motion == .arc ? edit.sweep:360
            var axes=pose(edit.start+turn*f,edit.tilt)
            axes.origin=center+axes.back*(orbitDistance(axes.up)/zoom)
            camera=project(axes)
        case .panorama:
            var axes=pose(edit.start+360*f,edit.tilt)
            axes.origin=panoramaOrigin
            camera=project(axes,lens:focal*zoom)
        case .path:
            let u=edit.pathFraction(t)
            if let custom {
                camera=project(custom.camera(u,smooth:edit.smooth),lens:focal*zoom*custom.magnification(u))
            } else if let path {
                var measured=path.camera(fraction:u,aspect:aspect,smooth:edit.smooth)
                measured.right.w=focal*zoom
                camera=measured
            } else {
                var fallback=pose(edit.start,edit.tilt)
                fallback.origin=center+fallback.back*orbitDistance(fallback.up)
                camera=project(fallback)
            }
        }
        return FilmSample(camera:camera,look:edit.look(t))
    }
}
