import Foundation

/// A draft gets its permanent ID as soon as the shutter is pressed.
/// Only complete, 15-byte records are read after a process interruption.
final class Draft {
    private(set) var project: Project
    private var file: FileHandle?
    private var length: UInt64 = 0
    private var mustRewrite = false

    init(radius: Float?, location: Fix?, voxel: Float = 0.01, date: Date = Date(),fixedStation: Bool = false,
         maxRange: Float? = nil, minimumConfidence: Int? = nil, person:Bool = false) throws {
        let start = Bounds(low: .zero, high: .zero)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateFormat = "dd.MM. HH:mm:ss"
        project = Project(name: "Scan " + formatter.string(from: date), date: date, location: location,
                          extent: start, crop: start, count: 0, radius: radius, voxelSize:voxel)
        if fixedStation { project.fixedStation = true }
        project.maxRange=maxRange
        project.minimumConfidence=minimumConfidence
        if person {project.personMask=true}
        let folder = project.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try JSONEncoder().encode(project).write(to: folder.appendingPathComponent("draft.json"), options: .atomic)
            let path = folder.appendingPathComponent("cloud.bin")
            try Data().write(to: path, options: .withoutOverwriting)
            file = try FileHandle(forWritingTo: path)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func append(_ batch: [Point]) throws {
        guard let file else { throw CocoaError(.fileWriteUnknown) }
        let bytes = Project.encode(batch)
        try file.seek(toOffset: length)
        try file.write(contentsOf: bytes)
        length += UInt64(bytes.count)
    }

    /// Replace the journal atomically after changing the voxel grid. A failure
    /// leaves a recoverable cloud on disk and forces a complete save on finish.
    func replace(with cloud: Cloud) throws {
        try snapshot(Project.encode(cloud.points),voxel:cloud.voxel)
    }

    /// The live map moves and retires samples in place. The number of points
    /// alone can never tell whether this checkpoint matches the final scan.
    func snapshot(_ bytes:Data,voxel:Float,target:V? = nil) throws {
        if project.requestedVoxel==nil && voxel != project.voxelSize { project.requestedVoxel=project.voxelSize }
        project.voxelSize=voxel
        project.target=target
        mustRewrite = true
        let folder = project.folder
        let path = folder.appendingPathComponent("cloud.bin")
        try file?.close()
        file = nil
        try bytes.write(to:path,options:.atomic)
        try JSONEncoder().encode(project).write(to:folder.appendingPathComponent("draft.json"),options:.atomic)
        let next = try FileHandle(forWritingTo:path)
        length = UInt64(bytes.count)
        file = next
        mustRewrite = false
    }

    /// Keep a recoverable prefix on disk before iOS suspends the camera.
    func checkpoint() throws {
        try file?.synchronize()
    }

    func finish(points: [Point], bounds: Bounds, location: Fix?, heading: Double?,
                accuracy: Double?, height: Double?, pressure: Double?, frameCount: Int = 0, target: V? = nil, actualVoxel: Float? = nil,
                correctedFrames:Int? = nil, retiredPoints:Int? = nil,captureLog:CaptureLog?=nil) throws -> Project {
        guard !points.isEmpty else { throw ScanError.empty }
        try file?.synchronize()
        try file?.close()
        file = nil
        project.location = project.location ?? location
        project.magneticHeadingDegrees = heading
        project.headingAccuracyDegrees = accuracy
        project.relativeHeightChangeMeters = height
        project.pressureKPa = pressure
        if let actualVoxel, actualVoxel != project.voxelSize {
            if project.requestedVoxel == nil { project.requestedVoxel = project.voxelSize }
            project.voxelSize = actualVoxel
            mustRewrite = true
        }
        if let captureLog,captureLog.valid {project.captureLog=captureLog}
        if let correctedFrames {
            project.correctedFrames=correctedFrames
            project.retiredPoints=retiredPoints
            project.hasViewData=true
            mustRewrite=true
        }
        project.count = points.count
        project.frameCount = frameCount
        project.target = target
        project.extent = bounds
        project.crop = bounds
        try project.save(!mustRewrite && length == UInt64(points.count * 15) ? nil : points)
        try? FileManager.default.removeItem(at: project.folder.appendingPathComponent("draft.json"))
        return project
    }

    func discard() throws {
        try file?.close()
        file = nil
        if !FileManager.default.fileExists(atPath: project.folder.appendingPathComponent("project.json").path) {
            try FileManager.default.removeItem(at: project.folder)
        }
    }

    static func recover() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: Project.root, withIntermediateDirectories: true)
        for folder in try manager.contentsOfDirectory(at: Project.root, includingPropertiesForKeys: nil) {
            let metadata = folder.appendingPathComponent("draft.json")
            guard let raw = try? Data(contentsOf: metadata),
                  var project = try? JSONDecoder().decode(Project.self, from: raw),
                  project.id.uuidString == folder.lastPathComponent else { continue }
            if manager.fileExists(atPath: folder.appendingPathComponent("project.json").path) {
                try? manager.removeItem(at: metadata)
                continue
            }
            let cloud = folder.appendingPathComponent("cloud.bin")
            let bytes = try Data(contentsOf: cloud)
            project.count = bytes.count / 15
            if project.count == 0 {
                try? manager.removeItem(at: folder)
                continue
            }
            if !bytes.count.isMultiple(of: 15) {
                try bytes.prefix(project.count*15).write(to: cloud, options: .atomic)
            }
            var extent = Bounds()
            for point in try project.load() { extent.add(point.p) }
            let images = folder.appendingPathComponent("Frames")
            project.frameCount = (try? manager.contentsOfDirectory(at:images,includingPropertiesForKeys:nil,options:.skipsHiddenFiles).count) ?? 0
            project.extent = extent
            project.crop = extent
            project.name += " · wiederhergestellt"
            try project.save()
            try? manager.removeItem(at: metadata)
        }
    }
}
