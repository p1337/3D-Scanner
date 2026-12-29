import Foundation

enum RegistrationError: LocalizedError {
    case spread, inaccurate, same, tooMany, outside
    var errorDescription: String? {
        switch self {
        case .spread: return "Wähle mindestens drei weit auseinanderliegende Marken. Sie müssen ein deutliches Dreieck bilden."
        case .inaccurate: return "Die Marken passen nicht zusammen. Reihenfolge und Maßstab in beiden Scans prüfen."
        case .same: return "Wähle ein zweites Projekt."
        case .tooMany: return "Zusammen mehr als 20.000 Einzelbilder. Ohne Bilder verbinden oder die Aufnahme aufteilen."
        case .outside: return "Der verbundene Scan liegt außerhalb des unterstützten Messbereichs."
        }
    }
}

struct RigidPose {
    let right, up, back, translation: V
    static let unit = RigidPose([1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1])
    init(_ values: [Float]) {
        precondition(values.count == 16)
        func get(_ i: Int) -> V { V(values[i],values[i+1],values[i+2]) }
        right = get(0)
        up = get(4)
        back = get(8)
        translation = get(12)
    }
    func rotate(_ p: V) -> V { right*p.x + up*p.y + back*p.z }
    func position(_ p: V) -> V { rotate(p) + translation }

    /// Camera axes remain orthonormal. Only the translation is stored in
    /// sensor units, so the 5 m validity test on raw depth is unchanged.
    func header(_ original: FrameHeader, from: Float, to: Float, seconds: Double) throws -> FrameHeader {
        let scale = original.metricScale(from)
        guard (0.01...100).contains(scale), (0.01...100).contains(to) else { throw RecordIssue.corrupt }
        var values = original.cameraToScan
        for i in [0,4,8,12] {
            var vector = rotate(V(values[i],values[i+1],values[i+2]))
            if i == 12 { vector += translation / scale }
            values[i] = vector.x
            values[i+1] = vector.y
            values[i+2] = vector.z
        }
        let h = FrameHeader(width:original.width,height:original.height,
            imageWidth:original.imageWidth,imageHeight:original.imageHeight,
            intrinsics:original.intrinsics,cameraToScan:values,seconds:seconds,
            viaAR:original.viaAR,hasImage:original.hasImage,gray:original.gray,masked:true,
            overlap:original.overlap,target:nil,relativeScale:scale/to,
            manual:original.manual,detailScore:original.detailScore,depthFraction:original.depthFraction)
        try h.validate()
        return h
    }
}

struct ScanRegistration {
    let pose: RigidPose
    let stats: RSRegistration
    let tolerance: Float
    let refined: Bool
    var acceptable: Bool { stats.largest <= tolerance }

    init(fixed: [Point],moving: [Point],targets: [V],marks: [V],upright: Bool,polish: Bool,voxel: Float) throws {
        guard targets.count == marks.count, (3...12).contains(marks.count) else { throw RegistrationError.spread }
        let t = targets.flatMap { [$0.x,$0.y,$0.z] }
        let m = marks.flatMap { [$0.x,$0.y,$0.z] }
        let n = Int32(marks.count), gravity: Int32 = upright ? 1:0
        var transform = [Float](repeating:0,count:16)
        var fit = rsRegister(t,m,n,gravity,&transform)
        guard fit.status>0 else { throw RegistrationError.spread }
        let gate = min(0.10,max(0.025,voxel*3))
        if polish && fit.largest<=gate && fixed.count>=50 && moving.count>=50 {
            func xyz(_ points: [Point]) -> [Float] {
                var out = [Float]()
                out.reserveCapacity(points.count*3)
                for point in points {
                    out.append(point.p.x)
                    out.append(point.p.y)
                    out.append(point.p.z)
                }
                return out
            }
            try Task.checkCancellation()
            var candidate = transform
            let check = rsPolish(xyz(fixed),Int32(fixed.count),xyz(moving),Int32(moving.count),
                                 t,m,n,gravity,voxel,&candidate)
            try Task.checkCancellation()
            if check.status>0,check.largest<=gate {
                fit = check
                transform = candidate
            }
        }
        tolerance = gate
        stats = fit
        pose = RigidPose(transform)
        refined = fit.status == 2
    }

    /// Only the verification overlay uses false colours and downsampling.
    func preview(_ a: [Point], _ b: [Point]) -> (points:[Point],bounds:Bounds) {
        var points = [Point](), bounds = Bounds()
        for (src,transform,color) in [(a,RigidPose.unit,SIMD3<UInt8>(56,230,200)),(b,pose,SIMD3<UInt8>(255,146,58))] {
            for i in stride(from:0,to:src.count,by:max(1,(src.count+149999)/150000)) {
                let p = transform.position(src[i].p)
                bounds.add(p)
                points.append(Point(p:p,rgb:color))
            }
        }
        return (points,bounds)
    }
}

extension Project {
    /// A shared origin and independent output files. No writes to either source.
    func merged(with second: Project, alignment: ScanRegistration, keepFrames: Bool,
                progress: (Double) -> Void) throws -> Project {
        guard alignment.acceptable else { throw RegistrationError.inaccurate }
        guard id != second.id else { throw RegistrationError.same }
        let frameTotal = keepFrames ? (frameCount ?? 0)+(second.frameCount ?? 0) : 0
        guard frameTotal<=FrameItem.maxCount else { throw RegistrationError.tooMany }
        let spacing = max(0.002,min(0.08,min(voxelSize ?? 0.01,second.voxelSize ?? 0.01)))
        var cloud = Cloud(voxel:spacing)
        let sources = [(self,RigidPose.unit),(second,alignment.pose)]
        for (index,pair) in sources.enumerated() {
            let (source,pose) = pair
            let stored = try source.load()
            var accepted = 0
            for (i,sample) in stored.enumerated() where source.crop.contains(sample.p) {
                if i%16384 == 0 { try Task.checkCancellation() }
                let p = pose.position(sample.p)
                guard abs(p.x)<10000 && abs(p.y)<10000 && abs(p.z)<10000 else { throw RegistrationError.outside }
                while cloud.points.count>=Cloud.limit {
                    guard cloud.voxel<0.0799 else { throw RecordIssue.tooManyPoints }
                    cloud = cloud.coarsened()
                }
                cloud.insert(p,color:sample.rgb,view:sample.facing(pose.rotate(sample.direction)))
                accepted += 1
            }
            guard accepted>0 else { throw ScanError.empty }
            progress(Double(index+1)*0.10)
        }
        var copy = self
        copy.id = UUID()
        copy.forkHistory(from:self)
        copy.name = String(name.prefix(32))+" + "+String(second.name.prefix(32))
        copy.date = Date()
        copy.extent = cloud.extent
        copy.crop = cloud.extent
        copy.fixedStation = nil
        copy.hasViewData = hasViewData==true || second.hasViewData==true ? true:nil
        copy.minimumConfidence = min(minimumConfidence ?? 1,second.minimumConfidence ?? 1)
        copy.maxRange = max(maxRange ?? 5,second.maxRange ?? 5)
        copy.correctedFrames=nil
        copy.retiredPoints=nil
        copy.personMask=nil
        copy.count = cloud.points.count
        copy.voxelSize = cloud.voxel
        copy.requestedVoxel = cloud.voxel>spacing ? spacing:nil
        copy.radius = nil
        copy.target = nil
        copy.favorite = false
        copy.meshRecipe = nil
        copy.highConfidenceOnly = nil
        copy.filterDepthEdges = nil
        copy.useFrameMasks = true
        copy.cleanedGeometry = cleanedGeometry == true || second.cleanedGeometry == true
        copy.frameCount = frameTotal
        let firstCount=frameCount ?? 0
        var starts=cameraCuts ?? []
        if firstCount>0,firstCount<frameTotal {starts.append(firstCount+1)}
        starts.append(contentsOf:(second.cameraCuts ?? []).map{firstCount+$0})
        copy.cameraCuts=frameTotal==0 || starts.isEmpty ? nil:starts
        copy.excludedFrames = nil
        let tags = Set((labels ?? [])+(second.labels ?? [])+["Verbunden"])
        copy.labels = Array(tags.sorted().prefix(100))
        let fm = FileManager.default
        try fm.createDirectory(at:copy.folder,withIntermediateDirectories:false)
        do {
            if frameTotal>0 {
                var serial = 0, skipped = [Int]()
                var last = -0.5
                for (source,pose) in sources {
                    let skip = Set(source.excludedFrames ?? [])
                    var offset: Double?
                    for item in try source.frames() {
                        try Task.checkCancellation()
                        let original = try item.header()
                        let scale = original.metricScale(source.scaleFromSensor ?? 1)
                        if offset == nil { offset = last+0.5-original.seconds }
                        last = max(last+0.001,original.seconds+(offset ?? 0))
                        // Keep the relative order even for extended time-lapse input.
                        last = min(last,86300+Double(serial)/1000)
                        let next = try pose.header(original,from:source.scaleFromSensor ?? 1,
                                                   to:copy.scaleFromSensor ?? 1,seconds:last)
                        var raw = try source.fittingPixels(item,original)
                        original.applyMask(to:&raw) { p in
                            let metric = p*scale
                            guard source.crop.contains(metric) else { return false }
                            if let radius = source.radius,let target = source.target {
                                let d = metric-target
                                return (d*d).sum()<=radius*radius
                            }
                            return true
                        }
                        serial += 1
                        if skip.contains(item.id) { skipped.append(serial) }
                        try copy.frame(serial).save(header:next,pixels:raw,from:item.image(original.suffix))
                        progress(0.20+0.78*Double(serial)/Double(frameTotal))
                    }
                }
                guard frameTotal==serial else { throw RecordIssue.corrupt }
                if !skipped.isEmpty { copy.excludedFrames = skipped }
            }
            try Task.checkCancellation()
            try copy.save(cloud.points)
            progress(1)
            return copy
        } catch {
            try? fm.removeItem(at:copy.folder)
            throw error
        }
    }
}
