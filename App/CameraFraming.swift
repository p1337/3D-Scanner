import Foundation

enum CameraFraming:String,CaseIterable {
    case wide="Weit",fill="Display"
    var description:String {
        switch self {
        case .wide:return "Ganzes Kamerabild"
        case .fill:return "Display füllen"
        }
    }
}

/// K is normalized to the original landscape camera buffer. Compare the
/// diagonal of its pinhole model to the diagonal of a 36 × 24 mm frame.
struct ScanLens:Equatable {
    var aspect:Double = 4/3
    var nativeMM:Double?
    static func calibrated(_ k:SIMD4<Float>,width:Int,height:Int) -> Self? {
        guard width>=8,height>=8,(0.2...10).contains(k.x),(0.2...10).contains(k.y) else {return nil}
        let aspect=Double(width)/Double(height)
        guard (1...2.2).contains(aspect) else {return nil}
        let diagonal=sqrt(1872.0)
        let a=1/Double(k.x),b=1/Double(k.y)
        let mm=diagonal/sqrt(a*a+b*b)
        guard mm.isFinite,(10...100).contains(mm) else {return nil}
        return Self(aspect:aspect,nativeMM:mm)
    }
    /// The AR view and every registered mask use exactly the same rectangle.
    /// For an unusually short window shrink both axes together.
    func frames(in size:CGSize,mode:CameraFraming) -> (view:CGSize,crop:CGSize,center:CGPoint) {
        let w=max(1,size.width),h=max(1,size.height)
        let sensorHeight=CGFloat(aspect)
        if mode == .fill {
            let frame=CGSize(width:w,height:h)
            return (frame,frame,CGPoint(x:w/2,y:h/2))
        }
        let width=min(w,h/sensorHeight)
        let height=width*sensorHeight
        let crop=CGSize(width:width,height:height)
        // Bottom controls take more room than the top toolbar.
        let shift=min((h-height)*0.32,h*0.058)
        return (crop,crop,CGPoint(x:w/2,y:h*0.5-shift))
    }
}

/// Display-only distance. Reject stale returns, damp sub-centimetre chatter
/// and switch immediately at a foreground/background discontinuity.
struct LaserReadout {
    private var lastTime:Double?
    private var filtered:Float?
    private var shown:Int?
    mutating func update(metres:Float?,time:Double) -> Int? {
        guard let z=metres,z.isFinite,z>0,z<=6 else {
            filtered=nil;lastTime=nil;shown=nil
            return nil
        }
        let dt=time-(lastTime ?? -.infinity)
        var v=z
        if let old=filtered,dt>0,dt<0.24,abs(old-z)<min(0.06,0.015+0.016*z) {
            v=old+(z-old)*Float(1-exp(-dt/0.065))
        }
        filtered=v
        lastTime=time
        if let prior=shown,abs(v*100-Float(prior))<0.72 {return prior}
        let cm=Int((v*100).rounded())
        shown=cm
        return cm
    }
}
