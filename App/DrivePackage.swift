import Foundation
#if os(iOS)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

/// The log is an allow-list, not a redacted copy of a project. No paths,
/// point positions, images, dates, text recognized in photos or project IDs.
struct DriveReport:Codable {
    struct FrameSummary:Codable {
        var sampled=0,photos=0,grayscale=0,manual=0,masked=0,unreadable=0
        var overlap:Float?
        var depthFraction:Float?
        var detail:Float?
    }
    struct Result:Codable {
        let stage:ModelVersion.Stage
        let quality:ModelQuality?
        let pitchMM:Float?
        let faces:Int?
        let photos:Int?
        let texturePercent:Int?
        let usesDepth:Bool
        let adjusted:Bool
        let normalDistance:Bool?
        let liveSupport:Bool?
        init(_ entry:ModelVersion) {
            stage=entry.stage
            quality=entry.recipe?.quality ?? (entry.recipe==nil ? nil:.standard)
            pitchMM=entry.pitch.map {$0*1000}
            faces=entry.triangles
            photos=entry.photos
            texturePercent=entry.coverage
            usesDepth=entry.recipe?.fusion ?? false
            adjusted=entry.recipe?.adjustedSpacing != nil
            normalDistance=entry.recipe?.normalDistance
            liveSupport=entry.recipe?.liveSupport
        }
    }
    let schema:Int
    let exportBuild:Int
    let systemMajor:Int
    let systemMinor:Int
    let pointCount:Int
    let visiblePoints:Int?
    let frameCount:Int
    let selectedFrames:Int
    let pointSpacingMM:Float?
    let requestedSpacingMM:Float?
    let rangeMeters:Float?
    let minimumConfidence:Int?
    let fixedStation:Bool
    let groundAligned:Bool
    let wallAligned:Bool
    let correctedFrames:Int?
    let retiredPoints:Int?
    let capture:CaptureLog?
    let frameSummary:FrameSummary
    let selected:Result?
    let recent:[Result]

    init(_ project:Project,visiblePoints:Int?=nil) throws {
        schema=2
        let system=ProcessInfo.processInfo.operatingSystemVersion
        exportBuild=Int(Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "") ?? 0
        systemMajor=system.majorVersion
        systemMinor=system.minorVersion
        pointCount=project.count
        self.visiblePoints=visiblePoints
        frameCount=project.frameCount ?? 0
        selectedFrames=project.usedFrameCount
        pointSpacingMM=project.voxelSize.map {$0*1000}
        requestedSpacingMM=project.requestedVoxel.map {$0*1000}
        rangeMeters=project.maxRange
        minimumConfidence=project.minimumConfidence
        fixedStation=project.fixedStation == true
        groundAligned=project.groundAligned == true
        wallAligned=project.wallAligned == true
        correctedFrames=project.correctedFrames
        retiredPoints=project.retiredPoints
        guard project.captureLog?.valid != false,project.validVersions else {throw RecordIssue.corrupt}
        capture=project.captureLog
        selected=project.currentVersion.map(Result.init)
        recent=(project.versions ?? []).suffix(64).map(Result.init)
        // Do not open the colour images or depth payloads for log-only export.
        var stats=FrameSummary()
        var overlap=[Float](),depth=[Float](),detail=[Float]()
        let size=min(512,max(0,frameCount))
        for i in 0..<size {
            try Task.checkCancellation()
            let index=size==1 ? 1:1+i*(frameCount-1)/(size-1)
            guard let h=try? project.frame(index).header() else {stats.unreadable+=1;continue}
            stats.sampled+=1
            if h.hasImage {stats.photos+=1}
            if h.gray {stats.grayscale+=1}
            if h.manual==true {stats.manual+=1}
            if h.masked {stats.masked+=1}
            if let value=h.overlap,(0...1).contains(value) {overlap.append(value)}
            if let value=h.depthFraction {depth.append(value)}
            if let value=h.detailScore {detail.append(value)}
        }
        func average(_ x:[Float])->Float? {x.isEmpty ? nil:x.reduce(0,+)/Float(x.count)}
        stats.overlap=average(overlap)
        stats.depthFraction=average(depth)
        stats.detail=average(detail)
        frameSummary=stats
    }
    func data() throws->Data {
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        return try encoder.encode(self)
    }
}

/// A pair of inexpensive, z-buffered point renders for inspecting large
/// backups without the original JPEGs. Use only visible, cropped points.
enum DrivePreview {
    static func render(_ points:[Point],size:Int=840,voxel:Float) throws -> Data {
        guard (64...1440).contains(size),!points.isEmpty else {throw RecordIssue.corrupt}
        var bounds=Bounds()
        for p in points {bounds.add(p.p)}
        let center=bounds.center
        let extent=bounds.high-bounds.low
        let span=max(extent.x,extent.y,extent.z)
        guard span.isFinite,span>0 else {throw RecordIssue.corrupt}
        let width=size*2+4
        var pixels=[UInt8](repeating:0,count:width*size*4)
        for i in 0..<(width*size) {
            let divider=(i%width)>=size && (i%width)<size+4
            pixels[4*i]=divider ? 48:18
            pixels[4*i+1]=divider ? 46:18
            pixels[4*i+2]=divider ? 54:22
            pixels[4*i+3]=255
        }
        let isRoom=max(extent.x,extent.z)>extent.y*1.35
        for view in 0...1 {
            let tilt:Float=view==0 ? (isRoom ? 0.87:0.14):Float.pi/2
            let yaw:Float=view==0 ? 0.32:0
            let ct=cos(tilt),st=sin(tilt),cy=cos(yaw),sy=sin(yaw)
            let horizontal=V(cy,0,-sy),vertical=V(-sy*st,ct,-cy*st),front=V(sy*ct,st,cy*ct)
            func projected(_ p:V)->V {
                let v=p-center
                return V((v*horizontal).sum(),(v*vertical).sum(),(v*front).sum())
            }
            var rectangle=Bounds()
            for item in points {rectangle.add(projected(item.p))}
            let dim=rectangle.high-rectangle.low
            let scale=Float(size)*0.925/max(0.000001,dim.x,dim.y)
            let radius=max(1,min(4,Int(min(4,max(0,voxel)*scale*0.52))))
            var depth=[Float](repeating:-.infinity,count:size*size)
            let offset=rectangle.center
            for (i,p) in points.enumerated() {
                if i&0x3fff==0 {try Task.checkCancellation()}
                if isRoom,p.view != 0,(p.direction*front).sum() < -0.07 {continue}
                let at=projected(p.p)-offset
                let x=Int((at.x*scale).rounded())+size/2,y=size/2-Int((at.y*scale).rounded())
                for j in -radius...radius where (0..<size).contains(y+j) {
                    for k in -radius...radius where (0..<size).contains(x+k) && k*k+j*j<=radius*radius+1 {
                        let spot=(y+j)*size+x+k
                        guard at.z>depth[spot] else {continue}
                        depth[spot]=at.z
                        let id=((y+j)*width+x+k+view*(size+4))*4
                        pixels[id]=p.rgb.x
                        pixels[id+1]=p.rgb.y
                        pixels[id+2]=p.rgb.z
                    }
                }
            }
        }
        return Data(pixels)
    }
    #if os(iOS)
    static func write(_ points:[Point],voxel:Float,to url:URL) throws {
        let size=840,width=size*2+4
        let rgba=try render(points,size:size,voxel:voxel)
        guard let provider=CGDataProvider(data:rgba as CFData),let space=CGColorSpace(name:CGColorSpace.sRGB),
              let image=CGImage(width:width,height:size,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:4*width,
                                space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),
                                provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent),
              let target=CGImageDestinationCreateWithURL(url as CFURL,UTType.jpeg.identifier as CFString,1,nil)
        else {throw RecordIssue.encoded}
        CGImageDestinationAddImage(target,image,[kCGImageDestinationLossyCompressionQuality:0.91] as CFDictionary)
        guard CGImageDestinationFinalize(target) else {throw RecordIssue.encoded}
    }
    #endif
}

enum DriveContents:Int,CaseIterable {
    case full,development,compact,log
    var title:String {
        switch self {
        case .full:return "Nur Projekt"
        case .development:return "Projekt + Diagnose"
        case .compact:return "Kompakte Diagnose"
        case .log:return "Nur Protokoll"
        }
    }
}

struct DrivePackage:Identifiable {
    let directory:URL
    let files:[URL]
    var id:URL {directory}

    static func sensor(_ report:SensorReport) throws -> Self {
        let fm=FileManager.default
        let dir=fm.temporaryDirectory.appendingPathComponent("Drive-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        do {
            let target=dir.appendingPathComponent("RaumScan-Sensor-"+UUID().uuidString+".json")
            try report.data().write(to:target,options:.atomic)
            return Self(directory:dir,files:[target])
        } catch {try? fm.removeItem(at:dir);throw error}
    }

    static func prepare(_ project:Project,contents:DriveContents,singlePacket:Bool=false) throws -> Self {
        guard !singlePacket || contents == .compact else {throw RecordIssue.corrupt}
        let fm=FileManager.default
        let directory=fm.temporaryDirectory.appendingPathComponent("Drive-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:directory,withIntermediateDirectories:false)
        let base=directory.appendingPathComponent("RaumScan-"+project.id.uuidString)
        var files=[URL]()
        do {
            try Task.checkCancellation()
            if contents == .full || contents == .development {
                let archive=base.appendingPathExtension("raumscan")
                try ProjectBackup.write(project,to:archive)
                try ProjectBackup.readArchive(archive,comparing:project)
                files.append(archive)
            }
            let includeGeometry=contents == .development || contents == .compact
            let visible=includeGeometry ? try project.load().filter {project.crop.contains($0.p)} : []
            if contents != .full {
                let report=base.appendingPathExtension("json")
                try DriveReport(project,visiblePoints:includeGeometry ? visible.count:nil).data().write(to:report,options:.atomic)
                files.append(report)
            }
            if includeGeometry {
                if !visible.isEmpty {
                    #if os(iOS)
                    let thumbnail=base.appendingPathExtension("jpg")
                    try DrivePreview.write(visible,voxel:project.voxelSize ?? 0.01,to:thumbnail)
                    files.append(thumbnail)
                    #endif
                    // A geometry companion keeps large originals inspectable
                    // without downloading the RGB-D archive. The compact mode
                    // intentionally contains no photos, camera poses or names.
                    let bytes=(try files[0].resourceValues(forKeys:[.fileSizeKey])).fileSize ?? 0
                    if contents == .compact || bytes>150_000_000 {
                        let cloud=base.appendingPathExtension("ply")
                        try Task.checkCancellation()
                        try Self.ply(visible).write(to:cloud,options:.atomic)
                        files.append(cloud)
                    }
                } else if contents == .compact {throw ScanError.empty}
            }
            try Task.checkCancellation()
            let packet=Self(directory:directory,files:files)
            if singlePacket {return try packet.compactArchive()}
            return packet
        } catch {
            try? fm.removeItem(at:directory)
            throw error
        }
    }

    /// One attachment for share extensions. The archive is intentionally a
    /// closed allowlist, independent of the files in the surrounding folder.
    func compactArchive() throws -> Self {
        guard files.map(\.pathExtension)==["json","jpg","ply"],
              let base=files.first?.deletingPathExtension(),
              base.deletingLastPathComponent().standardizedFileURL.path==directory.standardizedFileURL.path,
              base.lastPathComponent.hasPrefix("RaumScan-"),UUID(uuidString:String(base.lastPathComponent.dropFirst(9))) != nil
        else {throw RecordIssue.corrupt}
        for item in files {
            // NSURL can cache resource values. A preview might have been
            // replaced since the first read, so also check the name on disk.
            guard item.deletingPathExtension().path==base.path,
                  (try? FileManager.default.destinationOfSymbolicLink(atPath:item.path))==nil,
                  try FileManager.default.attributesOfItem(atPath:item.path)[.type] as? FileAttributeType == .typeRegular
            else {throw RecordIssue.corrupt}
        }
        let target=directory.appendingPathComponent("RaumScan-"+UUID().uuidString+".zip")
        guard let archive=rsBeginZip(target.path) else {throw CocoaError(.fileWriteUnknown)}
        var finished=false
        defer {
            rsFreeZip(archive)
            if !finished {try? FileManager.default.removeItem(at:target)}
        }
        for (entry,source) in zip(["Protokoll.json","Ansichten.jpg","Punktwolke.ply"],files) {
            try Task.checkCancellation()
            guard rsAddFile(archive,entry,source.path,0)==1 else {throw CocoaError(.fileWriteUnknown)}
        }
        guard rsFinishZip(archive)==1 else {throw CocoaError(.fileWriteUnknown)}
        try Task.checkCancellation()
        finished=true
        return Self(directory:directory,files:[target])
    }

    static func ply(_ points:[Point])->Data {
        let header="""
        ply
        format binary_little_endian 1.0
        comment metres Z up
        element vertex \(points.count)
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        end_header

        """
        var result=Data(header.utf8)
        result.append(Project.encode(points.map {Point(p:V($0.p.x,-$0.p.z,$0.p.y),rgb:$0.rgb)}))
        return result
    }

    /// The caller coordinates writes with the file provider. Never replace
    /// unknown file names, links or subdirectories in the chosen folder.
    func destinations(in root:URL,project:Project) throws->[(URL,URL)] {
        let stem="RaumScan-"+project.id.uuidString
        guard root.isFileURL,BackupEntry.separate(root,from:project.folder) else {throw RecordIssue.corrupt}
        return try files.map { file in
            let ext=file.pathExtension
            guard ["json","jpg","ply","raumscan"].contains(ext),file.lastPathComponent==stem+"."+ext else {
                throw RecordIssue.corrupt
            }
            let target=root.appendingPathComponent(file.lastPathComponent)
            if (try? FileManager.default.destinationOfSymbolicLink(atPath:target.path)) != nil {throw RecordIssue.corrupt}
            if FileManager.default.fileExists(atPath:target.path) {
                let info=try target.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                guard info.isRegularFile==true,info.isSymbolicLink != true else {throw RecordIssue.corrupt}
            }
            return (file,target)
        }
    }

    /// A force-quit can strand a staged copy. Only remove our own scratch
    /// directories, never a document provider target or a path from a scan.
    static func discardStaleStaging(in root:URL=FileManager.default.temporaryDirectory,now:Date=Date()) {
        let fm=FileManager.default
        let keys:Set<URLResourceKey>=[.isDirectoryKey,.isSymbolicLinkKey,.contentModificationDateKey]
        guard let dirs=try? fm.contentsOfDirectory(at:root,includingPropertiesForKeys:Array(keys)) else {return}
        for dir in dirs {
            let name=dir.lastPathComponent
            guard name.hasPrefix("Drive-"),UUID(uuidString:String(name.dropFirst(6))) != nil,
                  let info=try? dir.resourceValues(forKeys:keys),
                  info.isDirectory==true,info.isSymbolicLink != true,
                  let touched=info.contentModificationDate,now.timeIntervalSince(touched)>86400 else {continue}
            try? fm.removeItem(at:dir)
        }
    }

    func remove() {try? FileManager.default.removeItem(at:directory)}
}
