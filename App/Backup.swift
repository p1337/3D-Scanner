import Foundation

/// Sequential length-delimited records, integrity checked independently. The
/// importer creates fresh names, never interpreting archive bytes as file paths.
/// Holds only a single RGB-D pair (or one cloud) in memory at a time.
enum ProjectBackup {
    private static let magic = Data("RAUMSCAN-2\n".utf8)
    private static let maxProject = 1_048_576
    private static let maxPhoto = 32*1024*1024

    private static func writeBlock(_ data: Data,to file: FileHandle) throws {
        guard !data.isEmpty, data.count <= maxPhoto else { throw RecordIssue.corrupt }
        let crc = data.withUnsafeBytes { rsChecksum($0.baseAddress,Int32($0.count)) }
        let fields = [UInt32(data.count).littleEndian,crc.littleEndian]
        try fields.withUnsafeBytes { try file.write(contentsOf:$0) }
        try file.write(contentsOf:data)
    }
    private static func read(_ count: Int,from file: FileHandle) throws -> Data {
        guard var data = try file.read(upToCount:count) else { throw RecordIssue.corrupt }
        while data.count < count {
            guard let next = try file.read(upToCount:count-data.count), !next.isEmpty else { throw RecordIssue.corrupt }
            data.append(next)
        }
        return data
    }
    private static func block(_ file: FileHandle,max: Int) throws -> Data {
        let prefix = try read(8,from:file)
        let (size,crc) = prefix.withUnsafeBytes { raw -> (Int,UInt32) in
            (Int(UInt32(littleEndian:raw.loadUnaligned(as:UInt32.self))),
             UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:4,as:UInt32.self)))
        }
        guard size > 0, size <= max else { throw RecordIssue.corrupt }
        let data = try read(size,from:file)
        let actual = data.withUnsafeBytes { rsChecksum($0.baseAddress,Int32($0.count)) }
        guard crc == actual else { throw RecordIssue.corrupt }
        return data
    }

    private static func validate(_ p: Project) throws {
        guard (1...Cloud.limit).contains(p.count), p.name.utf8.count < 4096,
              (0...FrameItem.maxCount).contains(p.frameCount ?? 0),
              (0.01...100).contains(p.scaleFromSensor ?? 1),
              p.scanAxes?.valid != false,p.meshRecipe?.valid != false,p.validVersions,p.captureLog?.valid != false,
              (0.00001...10).contains(p.voxelSize ?? 0.01),
              (0.00001...10).contains(p.requestedVoxel ?? 0.01),
              (0.3...5).contains(p.maxRange ?? 5),
              (0...2).contains(p.minimumConfidence ?? 1),
              (p.correctedFrames ?? 0)>=0,(p.retiredPoints ?? 0)>=0,
              abs(p.date.timeIntervalSinceReferenceDate)<10_000_000_000,
              (p.labels?.count ?? 0) <= 1000 else { throw RecordIssue.corrupt }
        if let paths=p.flights {
            guard paths.count<=8,paths.allSatisfy(\.valid),Set(paths.map(\.id)).count==paths.count,
                  paths.reduce(0,{$0+$1.samples.count})<=2400 else {throw RecordIssue.corrupt}
        }
        if let fix = p.location {
            guard (-90...90).contains(fix.latitude), (-180...180).contains(fix.longitude),
                  (0...50_000_000).contains(fix.accuracy),
                  abs(fix.time.timeIntervalSinceReferenceDate)<10_000_000_000 else { throw RecordIssue.corrupt }
        }
        let readings = [p.magneticHeadingDegrees,p.headingAccuracyDegrees,p.relativeHeightChangeMeters,p.pressureKPa]
        guard readings.compactMap({$0}).allSatisfy({abs($0)<10_000_000}) else {throw RecordIssue.corrupt}
        if let target=p.target {
            guard abs(target.x)<10000 && abs(target.y)<10000 && abs(target.z)<10000 else {throw RecordIssue.corrupt}
        }
        if let records = p.measurements {
            guard records.count<=48, records.allSatisfy(\.valid),
                  Set(records.map(\.id)).count == records.count else { throw RecordIssue.corrupt }
        }
        if let sections = p.sections {
            guard sections.count<=48, sections.allSatisfy(\.valid),
                  Set(sections.map(\.id)).count == sections.count else { throw RecordIssue.corrupt }
        }
        if let starts=p.cameraCuts {
            let total=p.frameCount ?? 0
            guard starts.count<=total,Set(starts).count==starts.count,
                  starts.allSatisfy({$0>1 && $0<=total}) else {throw RecordIssue.corrupt}
        }
        if let excluded = p.excludedFrames, !excluded.isEmpty {
            let count = p.frameCount ?? 0
            guard excluded.count < count, Set(excluded).count == excluded.count,
                  excluded.allSatisfy({ $0>0 && $0<=count }) else { throw RecordIssue.corrupt }
        }
    }

    /// Only read the metadata block for the shelf. Restoration still verifies
    /// the complete archive. No folder is created and no frame is decoded here.
    static func inspect(_ url:URL) throws -> Project {
        let handle=try FileHandle(forReadingFrom:url)
        defer {try? handle.close()}
        let json:Data
        if try read(magic.count,from:handle)==magic {
            json=try block(handle,max:maxProject)
        } else {
            try handle.seek(toOffset:0)
            var header=Data()
            while header.count<=maxProject {
                guard let part=try handle.read(upToCount:4096),!part.isEmpty else {throw RecordIssue.corrupt}
                if let split=part.firstIndex(of:10) {
                    header.append(part.prefix(upTo:split))
                    break
                }
                header.append(part)
            }
            guard header.count<=maxProject else {throw RecordIssue.corrupt}
            json=header
        }
        let result=try JSONDecoder().decode(Project.self,from:json)
        try validate(result)
        return result
    }

    /// Construct a fresh point-only archive. Starting with an empty project
    /// prevents related metadata or excluded images surviving a new field.
    static func writeVisible(_ points:[Point],voxel:Float?,to url:URL) throws {
        guard (1...Cloud.limit).contains(points.count) else {throw RecordIssue.corrupt}
        var extent=Bounds()
        for sample in points {
            let p=sample.p
            guard abs(p.x)<=10000 && abs(p.y)<=10000 && abs(p.z)<=10000 else {throw RecordIssue.corrupt}
            extent.add(p)
        }
        let project=Project(name:"Geteilte Punktwolke",extent:extent,crop:extent,count:points.count,
                            voxelSize:voxel,frameCount:0)
        try validate(project)
        try Data().write(to:url,options:.withoutOverwriting)
        let file=try FileHandle(forWritingTo:url)
        defer {try? file.close()}
        try file.write(contentsOf:magic)
        try writeBlock(JSONEncoder().encode(project),to:file)
        try writeBlock(Project.encode(points),to:file)
        try file.synchronize()
    }

    static func verifyMetadata(_ expected:Project,_ actual:Project) throws {
        let encoder=JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard try encoder.encode(expected)==encoder.encode(actual) else {throw RecordIssue.corrupt}
    }

    static func write(_ p: Project,to url: URL) throws {
        try validate(p)
        let images = try p.frames()
        try Data().write(to:url,options:.withoutOverwriting)
        let file = try FileHandle(forWritingTo:url)
        defer { try? file.close() }
        try file.write(contentsOf:magic)
        let json = try JSONEncoder().encode(p)
        guard json.count <= maxProject else { throw RecordIssue.corrupt }
        try writeBlock(json,to:file)
        let cloud = try FrameItem.checkedData(p.folder.appendingPathComponent("cloud.bin"),max:p.count*15)
        guard cloud.count == p.count*15 else { throw RecordIssue.corrupt }
        try writeBlock(cloud,to:file)
        for image in images {
            try Task.checkCancellation()
            let frame = try image.header()
            let pixels = try FrameItem.checkedData(image.raw,max:frame.payloadSize)
            guard pixels.count == frame.payloadSize else { throw RecordIssue.corrupt }
            try writeBlock(try FrameItem.checkedData(image.metadata,max:65536),to:file)
            try writeBlock(pixels,to:file)
            try writeBlock(try FrameItem.checkedData(image.image(frame.suffix),max:maxPhoto),to:file)
        }
        if p.hasViewData==true {
            let views=try FrameItem.checkedData(p.viewURL,max:p.count*4)
            guard views.count==p.count*4 else {throw RecordIssue.corrupt}
            try writeBlock(views,to:file)
        }
        try file.synchronize()
    }

    @discardableResult
    static func readArchive(_ url: URL,comparing original: Project? = nil) throws -> Project {
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        let modern = try read(magic.count,from:file) == magic
        var p: Project
        let cloud: Data
        if modern {
            p = try JSONDecoder().decode(Project.self,from:block(file,max:maxProject))
            try validate(p)
            cloud = try block(file,max:p.count*15)
        } else {
            // Builds 8 and 10 used a JSON line followed by packed points.
            guard original == nil else { throw RecordIssue.corrupt }
            let data = try FrameItem.checkedData(url,max:12_000_000)
            guard let split = data.firstIndex(of:10), split <= maxProject else { throw RecordIssue.corrupt }
            p = try JSONDecoder().decode(Project.self,from:data.prefix(split))
            try validate(p)
            guard (p.frameCount ?? 0) == 0,p.hasViewData != true else { throw RecordIssue.corrupt }
            cloud = Data(data.dropFirst(split+1))
        }
        guard cloud.count == p.count*15 else { throw RecordIssue.corrupt }
        let fm = FileManager.default
        if let original {
            try verifyMetadata(original,p)
            guard original.id == p.id, original.frameCount == p.frameCount,
                  try Data(contentsOf:original.folder.appendingPathComponent("cloud.bin")) == cloud
                  else { throw RecordIssue.corrupt }
        } else {
            p.id = UUID()
            // An untrusted archive cannot join a local family by claiming its ID.
            p.rootProjectID=nil
            p.parentProjectID=nil
            p.name = String(p.name.prefix(70))+" · Kopie"
            try fm.createDirectory(at:p.folder,withIntermediateDirectories:false)
        }
        do {
            if original == nil {
                try cloud.write(to:p.folder.appendingPathComponent("cloud.bin"))
                let points = try p.load(includingView:false)
                var bounds = Bounds()
                for point in points {
                    for i in 0..<3 where abs(point.p[i]) > 10_000 || !point.p[i].isFinite { throw RecordIssue.corrupt }
                    bounds.add(point.p)
                }
                p.extent = bounds
                if !bounds.contains(p.crop.low) || !bounds.contains(p.crop.high) || !points.contains(where:{ p.crop.contains($0.p) }) {
                    p.crop = bounds
                }
                guard p.validVersions else {throw RecordIssue.corrupt}
            }
            if modern {
                let sources = try original?.frames()
                for i in 0..<(p.frameCount ?? 0) {
                    try Task.checkCancellation()
                    let metadata = try block(file,max:65536)
                    let header = try JSONDecoder().decode(FrameHeader.self,from:metadata)
                    try header.validate()
                    let pixels = try block(file,max:header.payloadSize)
                    let photo = try block(file,max:maxPhoto)
                    guard pixels.count == header.payloadSize else { throw RecordIssue.corrupt }
                    if let sources {
                        let item = sources[i]
                        guard try Data(contentsOf:item.metadata) == metadata, try Data(contentsOf:item.raw) == pixels,
                              try Data(contentsOf:item.image(header.suffix)) == photo else { throw RecordIssue.corrupt }
                    } else { try p.frame(i+1).save(header:header,pixels:pixels,image:photo) }
                }
                if p.hasViewData==true {
                    let views=try block(file,max:p.count*4)
                    guard views.count==p.count*4 else {throw RecordIssue.corrupt}
                    if let original {
                        guard try Data(contentsOf:original.viewURL)==views else {throw RecordIssue.corrupt}
                    } else {try views.write(to:p.viewURL)}
                }
                if let trailing = try file.read(upToCount:1), !trailing.isEmpty { throw RecordIssue.corrupt }
            }
            if original == nil { try p.save() }
            return p
        } catch {
            if original == nil { try? fm.removeItem(at:p.folder) }
            throw error
        }
    }
}
