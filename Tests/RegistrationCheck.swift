import Foundation

func testRegistration(_ directory: URL) throws {
    let fm = FileManager.default
    let zero = V.zero
    let offset = V(2,0.3,-1.7)
    func moved(_ p: V) -> V { V(p.z,p.y,-p.x)+offset }
    func close(_ a: V,_ b: V) -> Bool { let d = a-b; return (d*d).sum()<1e-10 }
    let marks = [zero,V(0.7,0,0),V(0.8,0.9,-0.5),V(0,0.1,-1.3)]
    let targets = marks.map(moved)
    let alignment = try ScanRegistration(fixed:[],moving:[],targets:targets,marks:marks,upright:true,polish:true,voxel:0.005)
    precondition(alignment.acceptable && !alignment.refined && alignment.stats.rms<1e-5)
    let flat = try? ScanRegistration(fixed:[],moving:[],targets:targets,marks:[zero,V(1,0,0),V(2,0,0),V(3,0,0)],
                                     upright:false,polish:false,voxel:0.01)
    precondition(flat==nil)
    let mismatch = try ScanRegistration(fixed:[],moving:[],targets:targets.reversed(),marks:marks,
                                         upright:true,polish:false,voxel:0.01)
    precondition(!mismatch.acceptable)
    let fixedScale: Float = 0.96, movingScale: Float = 1.04
    func session(_ name: String,_ scale: Float,_ color: UInt8) throws -> Project {
        let header = FrameHeader(width:16,height:12,imageWidth:240,imageHeight:320,
            intrinsics:SIMD4(1,1.3,0.5,0.5),cameraToScan:[1,0,0,0,0,1,0,0,0,0,1,0,0.1,0.2,0.3,1],
            seconds:0.8,viaAR:true,hasImage:true,gray:false,masked:false,overlap:nil,target:nil)
        var data = Data(count:header.payloadSize)
        var bounds = Bounds()
        var cloud = [Point]()
        data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for i in 0..<192 {
                let d: Float = 1+0.001*Float(i)
                let pos = header.point(at:i,z:d)!*scale
                cloud.append(Point(p:pos,rgb:SIMD3<UInt8>(color,11,80)))
                bounds.add(pos)
                bytes.storeBytes(of:d.bitPattern.littleEndian,toByteOffset:i*8,as:UInt32.self)
                bytes[i*8+4] = color
                bytes[i*8+5] = 11
                bytes[i*8+6] = 80
                bytes[i*8+7] = 2
            }
        }
        let output = Project(name:name,extent:bounds,crop:bounds,count:cloud.count,voxelSize:0.01,
                             frameCount:2,scaleFromSensor:scale,excludedFrames:[2])
        try output.save(cloud)
        for i in 1...2 {
            try output.frame(i).save(header:header,pixels:data,image:Data((name+String(i)).utf8))
        }
        return output
    }
    let reference = try session("one",fixedScale,31)
    var moving = try session("two",movingScale,64)
    defer { for item in [reference,moving] { try? fm.removeItem(at:item.folder) } }
    moving.crop.high.x = 0.1*movingScale
    let original = try moving.load()
    let kept = original.filter{ moving.crop.contains($0.p) }
    precondition(kept.count==96)
    let overlay = alignment.preview(try reference.load(),kept)
    let overlayPoint = overlay.points.last!
    precondition(close(overlayPoint.p,moved(kept.last!.p)) && overlayPoint.rgb.x==255)
    let output = try reference.merged(with:moving,alignment:alignment,keepFrames:true) { value in
        precondition((0...1).contains(value))
    }
    defer { try? fm.removeItem(at:output.folder) }
    precondition(output.count == 288 && output.frameCount==4 && output.excludedFrames == [2,4] && output.usedFrameCount == 2)
    let joined = try output.load()
    precondition(joined.last!.rgb.x==64 && close(joined.last!.p,moved(kept.last!.p)))
    let h = try output.frame(3).header()
    precondition(abs(h.metricScale(output.scaleFromSensor!)-movingScale)<1e-6)
    precondition(close(h.point(at:0,z:1)!*movingScale,moved(original[0].p)))
    precondition(h.point(at:0,z:5)==nil)
    let time = try output.frames().map { try $0.header().seconds }
    precondition(time==time.sorted() && Set(time).count==4)
    let noPictures = try reference.merged(with:moving,alignment:alignment,keepFrames:false) { _ in }
    defer { try? fm.removeItem(at:noPictures.folder) }
    precondition(noPictures.count==288 && noPictures.frameCount==0 && noPictures.usedFrameCount==0)
    let backup = directory.appendingPathComponent("merged.raumscan")
    try ProjectBackup.write(output,to:backup)
    let copy = try ProjectBackup.readArchive(backup)
    defer { try? fm.removeItem(at:copy.folder) }
    precondition(output.cameraCuts==[3] && copy.cameraCuts==[3] && noPictures.cameraCuts==nil)
    let path=try CameraPath.load(copy)
    precondition(path.cuts==1 && path.count==2)
    let first=path.camera(fraction:0.49,aspect:1)
    let second=path.camera(fraction:0.51,aspect:1)
    precondition(abs(first.eye.x-0.1*fixedScale)<1e-5 && abs(second.eye.x-(2+0.3*movingScale))<1e-5)
    try fm.removeItem(at:reference.folder)
    try fm.removeItem(at:moving.folder)
    let raw = try Data(contentsOf:output.frame(4).photo)
    precondition(raw==Data("two2".utf8))
    var settings = RebuildSettings()
    settings.skip = Set(copy.excludedFrames ?? [])
    let recomputed = try copy.rebuild(settings) { _ in }
    defer { try? fm.removeItem(at:recomputed.folder) }
    let points = try recomputed.load()
    precondition(points.count==288)
    for p in points { precondition(joined.contains { close($0.p,p.p) && $0.rgb==p.rgb }) }
    try copy.exportRGBD(to:directory.appendingPathComponent("MergedRGBD.zip"),skipping:settings.skip){_ in}
    try copy.exportImages(to:directory.appendingPathComponent("Merged.zip"),withDepth:true,skipping:settings.skip) { _ in }
    print("Registered 0.96× and 1.04× scans retaining 288/288 points after masking, backup, source removal and RGB-D rebuild")
}
