import Foundation

enum SubjectError:LocalizedError {
    case missing,small,empty
    var errorDescription:String? {
        switch self {
        case .missing:return "Hier fehlt eine verlässliche Tiefe. Tippe etwas weiter innerhalb des Motivs."
        case .small:return "Zu wenige zusammenhängende Tiefenwerte. Wähle eine andere Stelle oder vergrößere den Radius."
        case .empty:return "Keine passenden Punkte im sichtbaren Ausschnitt. Prüfe den Zuschnitt oder wähle ein anderes Bild."
        }
    }
}

struct CutoutSettings {
    var radius:Float=0.5
    var thickness:Float=0.2
    var vision=true
}

/// A visible surface in a calibrated depth raster. Coordinates of touches
/// and Vision labels are upright, depth pixels use the landscape sensor.
struct SubjectView {
    enum Vote {case surface,behind,other,unknown}
    let width:Int,height:Int
    let mask:[UInt8]
    let usedVision:Bool
    let seed:V
    let samples:[V]
    private let distances:[Float]
    private let center:V,right:V,up:V,forward:V
    private let k:SIMD4<Float>
    private let scale:Float

    static func uv(_ i:Int,_ w:Int,_ h:Int) -> SIMD2<Float> {
        SIMD2(1-(Float(i/w)+0.5)/Float(h),(Float(i%w)+0.5)/Float(w))
    }

    init(photo:PhotoDepth,pixels:Data,touch:SIMD2<Float>,labels:InstanceMap?,radius:Float,anchor:V?=nil) throws {
        let header=photo.header
        guard pixels.count==header.payloadSize, (0.03...5.0).contains(radius),
              let first=photo.hit(touch) else {throw SubjectError.missing}
        let w=header.width,h=header.height
        width=w
        height=h
        let factor=photo.scale
        scale=factor
        let m=header.cameraToScan
        center=V(m[12],m[13],m[14])*factor
        right=V(m[0],m[1],m[2])
        up=V(m[4],m[5],m[6])
        forward = -V(m[8],m[9],m[10])
        k=header.intrinsics
        let focus=anchor ?? first.point
        seed=focus
        let label=labels?.label(first.image) ?? 0
        let cell=Int(first.image.y*Float(w))+w*Int((1-first.image.x)*Float(h))
        let count=w*h
        guard (0..<count).contains(cell) else {throw SubjectError.missing}
        var depth=[Float](repeating:0,count:count)
        var possible=[UInt8](repeating:0,count:count)
        pixels.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in
            for i in 0..<count where bytes[8*i+7]&3>0 {
                let z=Float(bitPattern:UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:8*i,as:UInt32.self)))
                guard let p=header.point(at:i,z:z) else {continue}
                depth[i]=z*factor
                let d=p*factor-focus
                guard bytes[8*i+7]&128==0,(d*d).sum()<=radius*radius else {continue}
                possible[i]=1
                if label != 0,labels?.label(Self.uv(i,w,h))==label {possible[i]=2}
            }
        }
        guard possible[cell]>0 else {throw SubjectError.missing}
        // With a reliable foreground mask, keep the same instance across
        // narrow gaps. In S/W use a seeded surface with a depth discontinuity
        // guard. Neither method fills holes with invented measurements.
        var vision=label != 0 && possible[cell]==2
        var members=[Int]()
        if vision {
            members=possible.indices.filter{possible[$0]==2}
            if members.count<16 {members=[];vision=false}
        }
        if !vision {
            possible[cell]=0
            members=[cell]
            var cursor=0
            while cursor<members.count {
                if cursor%4096==0 {try Task.checkCancellation()}
                let i=members[cursor]
                let x=i%w,y=i/w
                let gate=max(0.012*factor,min(0.06*factor,depth[i]*0.019))
                func include(_ n:Int) {
                    if possible[n]>0,abs(depth[n]-depth[i])<=gate {
                        possible[n]=0
                        members.append(n)
                    }
                }
                if x>0 {include(i-1)}
                if x<w-1 {include(i+1)}
                if y>0 {include(i-w)}
                if y<h-1 {include(i+w)}
                cursor+=1
            }
        }
        guard members.count>=12 else {throw SubjectError.small}
        var bits=[UInt8](repeating:0,count:count)
        for i in members {bits[i]=1}
        var landmarks=[V]()
        for j in stride(from:0,to:members.count,by:max(1,(members.count+191)/192)) {
            let i=members[j]
            if let p=header.point(at:i,z:depth[i]/factor) {landmarks.append(p*factor)}
        }
        mask=bits
        distances=depth
        samples=landmarks
        usedVision=vision
    }

    /// Instance IDs are local to each photograph. A repeated number is
    /// insufficient. Require shared, visible 3D points in the new frame.
    static func correspondence(_ landmarks:[V],photo:PhotoDepth,labels:InstanceMap) -> SIMD2<Float>? {
        var votes=[Int](repeating:0,count:256)
        var locations=[SIMD2<Float>](repeating:.zero,count:256)
        var visible=0
        for p in landmarks {
            guard let xy=photo.projection(p) else {continue}
            visible+=1
            let k=Int(labels.label(xy))
            guard k>0 else {continue}
            if votes[k]==0 {locations[k]=xy}
            votes[k]+=1
        }
        guard let i=votes.indices.max(by:{votes[$0]<votes[$1]}),votes[i]>=6,
              votes[i]*100>=55*visible else {return nil}
        return locations[i]
    }

    func classify(_ point:V,thickness:Float,margin:Float) -> Vote {
        let d=point-center
        let z=(d*forward).sum()
        guard z>0.01*scale else {return .unknown}
        let px=((d*right).sum()*k.x/z+k.z)*Float(width)
        let py=(k.w-(d*up).sum()*k.y/z)*Float(height)
        guard px>=0,px<Float(width),py>=0,py<Float(height) else {return .unknown}
        let i=Int(py)*width+Int(px)
        let distance=distances[i]
        guard distance>0 else {return .unknown}
        let gap=z-distance
        let tolerance=max(margin,z*0.012)
        if abs(gap)<=tolerance {return mask[i]==1 ? .surface:.other}
        if gap>tolerance && gap<=thickness && mask[i]==1 {return .behind}
        return .unknown
    }
}

struct SubjectVolume {
    let views:[SubjectView]
    let settings:CutoutSettings
    let crop:Bounds
    let margin:Float
    var recognized:Int {views.filter(\.usedVision).count}

    func includes(_ p:V) -> Bool {
        guard let first=views.first,crop.contains(p) else {return false}
        let delta=p-first.seed
        guard (delta*delta).sum()<=settings.radius*settings.radius else {return false}
        var positive=0,negative=0,behind=0
        for v in views {
            switch v.classify(p,thickness:settings.thickness,margin:margin) {
            case .surface: positive+=1
            case .other: negative+=1
            case .behind: behind+=1
            case .unknown: break
            }
        }
        return positive>0 ? positive>=negative : behind>0 && negative==0
    }

    func select(_ points:[Point]) throws -> [Point] {
        var result=[Point]()
        for i in points.indices {
            if i%4096==0 {try Task.checkCancellation()}
            let p=points[i]
            if includes(p.p) {result.append(p)}
        }
        guard result.count>=12 else {throw SubjectError.empty}
        return result
    }

    /// Create a new scan with the same coordinate system and its own
    /// selection bits. Images and metric values in the source stay immutable.
    func save(_ points:[Point],project:Project,progress:(Double)->Void) throws -> Project {
        guard let first=views.first,points.count>=12 else {throw SubjectError.empty}
        var bounds=Bounds()
        for p in points {bounds.add(p.p)}
        var next=project
        next.id=UUID()
        next.forkHistory(from:project)
        next.date=Date()
        next.name=String(project.name.prefix(65))+" · Freigestellt"
        next.extent=bounds
        next.crop=bounds
        next.count=points.count
        next.target=first.seed
        next.radius=settings.radius
        next.useFrameMasks=true
        next.cleanedGeometry=true
        next.sections=nil
        next.measurements=nil
        next.favorite=false
        let files=try project.frames()
        let fm=FileManager.default
        try fm.createDirectory(at:next.folder,withIntermediateDirectories:false)
        do {
            for (i,file) in files.enumerated() {
                try Task.checkCancellation()
                var header=try file.header()
                let factor=header.metricScale(project.scaleFromSensor ?? 1)
                var raw=try project.fittingPixels(file,header)
                header.masked=true
                header.target=first.seed/factor
                header.applyMask(to:&raw) { includes($0*factor) }
                try next.frame(file.id).save(header:header,pixels:raw,from:file.image(header.suffix))
                progress(Double(i+1)/Double(files.count+1))
            }
            try Task.checkCancellation()
            try next.save(points)
            progress(1)
            return next
        } catch {
            try? fm.removeItem(at:next.folder)
            throw error
        }
    }
}
