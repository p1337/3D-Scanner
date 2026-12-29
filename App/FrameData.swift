import Foundation

enum RecordIssue: LocalizedError {
    case space, corrupt, limit, missing, tooManyPoints, encoded
    var errorDescription: String? {
        switch self {
        case .space: return "Wenig Speicher. Bildaufnahme gestoppt, die Punktwolke läuft weiter."
        case .corrupt: return "Die Aufnahme ist unvollständig oder beschädigt."
        case .limit: return "Bildlimit erreicht. Die Punktwolke läuft weiter."
        case .missing: return "Keine Einzelbilder für die Neuberechnung vorhanden."
        case .tooManyPoints: return "Mehr als 750.000 Punkte. Bitte einen größeren Punktabstand oder einen engeren Zuschnitt wählen."
        case .encoded: return "Bild konnte nicht gespeichert werden."
        }
    }
}

/// Each frame has its own colour image or depth preview. Keep the metric,
/// unrotated RGB-D samples and the rigid pose separate from editable scale/crop.
struct FrameHeader: Codable {
    let width, height: Int
    let imageWidth, imageHeight: Int
    let intrinsics: SIMD4<Float>
    let cameraToScan: [Float]
    let seconds: Double
    let viaAR: Bool
    let hasImage: Bool
    let gray: Bool
    let masked: Bool
    let overlap: Float?
    let target: V?
    // When two separately calibrated projects are registered, retain the
    // physical camera's depth scale and a rigid cameraToScan for every image.
    var relativeScale: Float?
    func metricScale(_ projectScale: Float) -> Float { projectScale*(relativeScale ?? 1) }
    var suffix: String { hasImage ? "jpg" : "png" }
    var payloadSize: Int { width*height*8 }
    func validate() throws {
        guard (8...2048).contains(width), (8...2048).contains(height), width*height <= 1_500_000,
              (8...8192).contains(imageWidth), (8...8192).contains(imageHeight),
              imageWidth*imageHeight <= 50_000_000,
              (0.01...12).contains(intrinsics.x), (0.01...12).contains(intrinsics.y),
              (0...1).contains(intrinsics.z), (0...1).contains(intrinsics.w),
              cameraToScan.count == 16, cameraToScan.allSatisfy({ abs($0) < 10_000 }),
              (0.0001...10000).contains(relativeScale ?? 1),
              seconds >= 0, seconds < 86400 else { throw RecordIssue.corrupt }
        let m = cameraToScan
        let a = V(m[0],m[1],m[2]), b = V(m[4],m[5],m[6]), c = V(m[8],m[9],m[10])
        let cross = V(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x)
        guard abs((a*a).sum()-1)<0.02, abs((b*b).sum()-1)<0.02, abs((c*c).sum()-1)<0.02,
              (cross*c).sum()>0.98, abs(m[3])<0.0001, abs(m[7])<0.0001, abs(m[11])<0.0001, abs(m[15]-1)<0.0001 else {
            throw RecordIssue.corrupt
        }
    }
    func point(at i: Int, z: Float) -> V? {
        guard z >= 0.2 && z <= 5 else { return nil }
        let k = intrinsics, m = cameraToScan
        let u = (Float(i%width)+0.5)/Float(width), v = (Float(i/width)+0.5)/Float(height)
        let x = (u-k.z)*z/k.x, y = (k.w-v)*z/k.y
        guard x*x+y*y+z*z <= 25 else { return nil }
        let a = V(m[0],m[1],m[2]), b = V(m[4],m[5],m[6])
        let c = V(m[8],m[9],m[10]), t = V(m[12],m[13],m[14])
        return (a*x + b*y) - c*z + t
    }
    func applyMask(to data: inout Data, visible: (V) -> Bool) {
        data.withUnsafeMutableBytes { bytes in
            let raw: UnsafeMutableRawBufferPointer = bytes
            for i in 0..<(width*height) where raw[i*8+7] != 0 {
                let z = Float(bitPattern:UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:i*8,as:UInt32.self)))
                if let p = point(at:i,z:z), !visible(p) { raw[i*8+7] |= 128 }
            }
        }
    }
}

struct FrameItem: Identifiable {
    static let maxCount = 20_000
    let root: URL
    let id: Int
    var name: String { String(format:"%06d",id) }
    var folder: URL { root.appendingPathComponent(name) }
    var metadata: URL { folder.appendingPathComponent("pose.json") }
    var raw: URL { folder.appendingPathComponent("depth.rgbd") }
    func image(_ ext: String) -> URL { folder.appendingPathComponent(name+"."+ext) }
    var photo: URL {
        let jpg = image("jpg")
        return FileManager.default.fileExists(atPath:jpg.path) ? jpg : image("png")
    }
    static func checkedData(_ url: URL, max: Int) throws -> Data {
        let meta = try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard meta.isRegularFile == true, meta.isSymbolicLink != true, let size = meta.fileSize,
              (1...max).contains(size) else { throw RecordIssue.corrupt }
        return try Data(contentsOf:url)
    }
    func header() throws -> FrameHeader {
        let rawJSON = try Self.checkedData(metadata,max:64*1024)
        let h = try JSONDecoder().decode(FrameHeader.self,from:rawJSON)
        try h.validate()
        return h
    }

    /// Publishing the whole directory is the commit. Interrupted writes remain
    /// hidden and are never counted as a complete picture.
    func save(header: FrameHeader, pixels: Data, image: Data) throws {
        guard !image.isEmpty, image.count<=32*1024*1024 else { throw RecordIssue.corrupt }
        try save(header:header,pixels:pixels) { url in try image.write(to:url) }
    }
    func save(header: FrameHeader, pixels: Data, from source: URL) throws {
        let meta = try source.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard meta.isRegularFile==true, meta.isSymbolicLink != true,let bytes = meta.fileSize,
              (1...32*1024*1024).contains(bytes) else { throw RecordIssue.corrupt }
        try save(header:header,pixels:pixels) { url in
            do { try FileManager.default.linkItem(at:source,to:url) }
            catch { try FileManager.default.copyItem(at:source,to:url) }
        }
    }
    private func save(header: FrameHeader,pixels: Data,writePhoto: (URL) throws -> Void) throws {
        try header.validate()
        guard (1...Self.maxCount).contains(id), pixels.count == header.payloadSize else { throw RecordIssue.corrupt }
        let fm = FileManager.default
        let work = root.appendingPathComponent(".tmp-"+UUID().uuidString)
        try fm.createDirectory(at:work,withIntermediateDirectories:true)
        do {
            try pixels.write(to:work.appendingPathComponent("depth.rgbd"))
            try writePhoto(work.appendingPathComponent(name+"."+header.suffix))
            try JSONEncoder().encode(header).write(to:work.appendingPathComponent("pose.json"))
            try fm.moveItem(at:work,to:folder)
        } catch {
            try? fm.removeItem(at:work)
            throw error
        }
    }
}

struct RebuildSettings {
    var spacing: Float = 0.01
    var adaptive = false
    var highestConfidence = false
    var objectMask = true
    var useCrop = false
    var cleanEdges = false
    var skip = Set<Int>()
}

extension Project {
    var framesRoot: URL { folder.appendingPathComponent("Frames") }
    func frame(_ id: Int) -> FrameItem { FrameItem(root:framesRoot,id:id) }
    func frames() throws -> [FrameItem] {
        let expected = frameCount ?? 0
        guard (0...FrameItem.maxCount).contains(expected) else { throw RecordIssue.corrupt }
        guard FileManager.default.fileExists(atPath:framesRoot.path) else {
            if expected != 0 { throw RecordIssue.corrupt }
            return []
        }
        let rows = try FileManager.default.contentsOfDirectory(at:framesRoot,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
        guard rows.count == expected else { throw RecordIssue.corrupt }
        let ids = try rows.map { url -> Int in
            guard let index = Int(url.lastPathComponent), (1...FrameItem.maxCount).contains(index),
                  url.lastPathComponent == frame(index).name else { throw RecordIssue.corrupt }
            return index
        }
        return ids.sorted().map(frame)
    }

    var usedFrameCount: Int { max(0,(frameCount ?? 0)-(excludedFrames?.count ?? 0)) }

    func selectedFrames(limit: Int) throws -> [FrameItem] {
        let skip = Set(excludedFrames ?? [])
        let all = try frames().filter { !skip.contains($0.id) }
        guard limit>0 else { return [] }
        if all.count <= limit { return all }
        if limit==1 { return [all[all.count/2]] }
        return (0..<limit).map { all[$0*(all.count-1)/(limit-1)] }
    }

    /// Keep persisted RGB-D samples immutable. Reproduce the filter flags of a
    /// reprocessed point cloud before using its frames in a subsequent fit.
    func fittingPixels(_ item: FrameItem, _ header: FrameHeader) throws -> Data {
        var data = try FrameItem.checkedData(item.raw,max:header.payloadSize)
        guard data.count == header.payloadSize else { throw RecordIssue.corrupt }
        let mask = useFrameMasks ?? true, highest = highConfidenceOnly ?? false
        let edges = filterDepthEdges ?? false
        if mask && !highest && !edges { return data }
        let w = header.width, h = header.height
        data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            func depth(_ i: Int) -> Float {
                Float(bitPattern:UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:i*8,as:UInt32.self)))
            }
            for i in 0..<(w*h) {
                let v = i*8+7
                if !mask { bytes[v] &= 3 }
                if highest && bytes[v] & 3 < 2 { bytes[v] = 0 }
                if edges && bytes[v] != 0 {
                    guard i>w, i<w*(h-1), i%w != 0, i%w != w-1 else { bytes[v] = 0; continue }
                    let z = depth(i), gate = max(0.018,z*0.035)
                    if abs(z-depth(i-1))>gate || abs(z-depth(i+1))>gate ||
                       abs(z-depth(i+w))>gate || abs(z-depth(i-w))>gate { bytes[v] = 0 }
                }
            }
        }
        return data
    }

    /// Image data is immutable. New edits get a new ID and a self-contained
    /// frame tree. A hard link only shares file content, never a project folder.
    func derived(points: [Point], bounds: Bounds, suffix: String,
                 configure: (inout Project) -> Void) throws -> Project {
        guard !points.isEmpty else { throw ScanError.empty }
        var copy = self
        copy.id = UUID()
        copy.name = String(name.prefix(66))+" · "+suffix
        copy.date = Date()
        copy.count = points.count
        copy.extent = bounds
        copy.crop = bounds
        copy.favorite = false
        configure(&copy)
        let fm = FileManager.default
        try fm.createDirectory(at:copy.folder,withIntermediateDirectories:false)
        do {
            for item in try frames() {
                try Task.checkCancellation()
                let next = copy.frame(item.id)
                try fm.createDirectory(at:next.folder,withIntermediateDirectories:true)
                for file in [item.metadata,item.raw,item.photo] {
                    let to = next.folder.appendingPathComponent(file.lastPathComponent)
                    do { try fm.linkItem(at:file,to:to) }
                    catch { try fm.copyItem(at:file,to:to) }
                }
            }
            try Task.checkCancellation()
            try copy.save(points)
            return copy
        } catch {
            try? fm.removeItem(at:copy.folder)
            throw error
        }
    }

    func rebuild(_ settings: RebuildSettings, progress: (Double) -> Void) throws -> Project {
        let images = try frames().filter { !settings.skip.contains($0.id) }
        guard !images.isEmpty else { throw RecordIssue.missing }
        var cloud = Cloud(voxel:settings.spacing)
        let projectScale = scaleFromSensor ?? 1
        guard (0.01...100).contains(projectScale) else { throw RecordIssue.corrupt }
        cloud.target = target
        cloud.radius = radius
        var batch = [ProjectedPoint]()
        for (index,file) in images.enumerated() {
            try Task.checkCancellation()
            let header = try file.header()
            let scale = header.metricScale(projectScale)
            guard (0.01...100).contains(scale) else { throw RecordIssue.corrupt }
            if cloud.target == nil, let center = header.target { cloud.target = center*scale }
            let raw = try FrameItem.checkedData(file.raw,max:header.payloadSize)
            guard raw.count == header.payloadSize else { throw RecordIssue.corrupt }
            let w = header.width, h = header.height
            batch.removeAll(keepingCapacity:true)
            batch.reserveCapacity(w*h)
            raw.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                func depth(_ i: Int) -> Float {
                    Float(bitPattern:UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:i*8,as:UInt32.self)))
                }
                for i in 0..<(w*h) {
                    let offset = i*8, flags = bytes[offset+7]
                    let confidence = flags & 3
                    guard confidence != 0, !settings.highestConfidence || confidence >= 2,
                          !settings.objectMask || flags & 128 == 0 else { continue }
                    let z = depth(i)
                    if settings.cleanEdges {
                        guard i>w, i<w*(h-1), i%w != 0, i%w != w-1 else { continue }
                        let gate = max(0.018,z*0.035)
                        if abs(z-depth(i-1))>gate || abs(z-depth(i+1))>gate ||
                           abs(z-depth(i+w))>gate || abs(z-depth(i-w))>gate { continue }
                    }
                    guard let native = header.point(at:i,z:z) else { continue }
                    let p = native*scale
                    guard !settings.useCrop || crop.contains(p) else { continue }
                    let rgb: UInt32 = UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:offset+4,as:UInt32.self))
                    batch.append(ProjectedPoint(x:p.x,y:p.y,z:p.z,rgb:rgb))
                }
            }
            while settings.adaptive && cloud.needsSpace(for:batch.count) {
                try Task.checkCancellation()
                cloud = cloud.coarsened()
            }
            batch.withUnsafeBufferPointer(cloud.merge)
            while settings.adaptive && cloud.points.count >= Cloud.limit && cloud.voxel<0.0799 {
                try Task.checkCancellation()
                cloud = cloud.coarsened()
                batch.withUnsafeBufferPointer(cloud.merge)
            }
            if cloud.points.count >= Cloud.limit { throw RecordIssue.tooManyPoints }
            progress(Double(index+1)/Double(images.count))
        }
        return try derived(points:cloud.points,bounds:cloud.extent,suffix:"Neu berechnet") { result in
            result.voxelSize = cloud.voxel
            result.requestedVoxel = cloud.voxel == settings.spacing ? nil : settings.spacing
            result.cleanedGeometry = nil
            result.target = cloud.target
            result.excludedFrames = settings.skip.sorted()
            result.useFrameMasks = settings.objectMask
            result.highConfidenceOnly = settings.highestConfidence
            result.filterDepthEdges = settings.cleanEdges
        }
    }
}
