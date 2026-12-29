import Foundation

@main
struct DataCheck {
    static func main() throws {
        setbuf(stdout,nil)
        let directory = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        try FileManager.default.createDirectory(at:Project.root,withIntermediateDirectories:true)
        testFeed()
        try testMarkers()
        try testCleaning()
        testOrbit()
        try testCameraPath()
        try testPlan(directory)
        try testRegistration(directory)
        try testChoice(directory)
        try testSurvey(directory)
        try testPhotoDepth()
        try testPhotoIndex()
        try testCutout(directory)
        try testHistory(directory)
        try testDrive(directory)
        testProjectFit()
        let bounds = Bounds(low:V(-0.2,-0.2,-2),high:V(0.2,0.2,-1))
        let pts = [Point(p:bounds.low,rgb:SIMD3<UInt8>(20,130,220)),Point(p:bounds.high,rgb:SIMD3<UInt8>(0,0,0))]
        var project = Project(name:"Lab",location:Fix(latitude:49.432198,longitude:10.123789,accuracy:400,time:Date()),
                              extent:bounds,crop:bounds,count:2,voxelSize:0.01)
        project.sections = [SectionRecord(name:"Grundriss",axis:"Z",level:-0.33,width:0.3,minLength:0.4,
                                          marks:[SIMD2(0,0),SIMD2(1,0),SIMD2(1,1)],closed:true,lines:true)]
        project.measurements = [MeasureRecord(name:"Span",marks:[bounds.low,bounds.high],closed:false)]
        let scaled = project.sections![0].rescaled(1.5)
        precondition(scaled.marks[1].x==1.5 && abs(scaled.level+0.495)<0.0001)
        let manager = FileManager.default
        defer { try? manager.removeItem(at:project.folder) }
        try project.save(pts)
        let archive = directory.appendingPathComponent("test.raumscan")
        var legacy = try JSONEncoder().encode(project)
        legacy.append(10)
        legacy.append(Project.encode(pts))
        let old = directory.appendingPathComponent("old.raumscan")
        try legacy.write(to:old)
        let legacyCopy = try ProjectBackup.readArchive(old)
        defer { try? manager.removeItem(at:legacyCopy.folder) }
        let legacyPoints = try legacyCopy.load()
        precondition(legacyCopy.measurements?.first?.marks.last == bounds.high)
        precondition(legacyCopy.sections?[0].closed==true && legacyCopy.sections?[0].marks.count==3)
        precondition(legacyCopy.id != project.id && legacyPoints.last?.p == pts.last?.p)
        for i in 1...3 {
            let item = project.frame(i)
            let header = FrameHeader(width:16,height:12,imageWidth:1200,imageHeight:1600,
                intrinsics:SIMD4<Float>(1,1.3,0.47,0.53),
                cameraToScan:[1,0,0,0, 0,1,0,0, 0,0,1,0, Float(i-1)*1.5,0,0,1],
                seconds:Double(i-1)/2,viaAR:i<3,hasImage:i<3,gray:i==3,masked:true,overlap:nil,target:nil)
            var bytes = Data(count:header.payloadSize)
            bytes.withUnsafeMutableBytes { (b: UnsafeMutableRawBufferPointer) in
                for j in 0..<(header.width*header.height) {
                    let z: Float = j==0 ? 6 : 1
                    b.storeBytes(of:z.bitPattern.littleEndian,toByteOffset:j*8,as:UInt32.self)
                    b[j*8+4] = UInt8(i*30)
                    b[j*8+5] = 90
                    b[j*8+6] = 170
                    b[j*8+7] = i == 3 ? 3 : (j%2 == 0 ? 1 : 2)
                }
            }
            header.applyMask(to:&bytes) { $0.y > 0 }
            try item.save(header:header,pixels:bytes,image:Data(("Image"+String(i)).utf8))
        }
        project.frameCount = 3
        try project.save()
        let frames = try project.frames()
        precondition(frames.map(\.id) == [1,2,3])
        var options = RebuildSettings()
        options.skip = [2]
        let rebuilt = try project.rebuild(options) { progress in precondition(progress>0 && progress<=1) }
        defer { try? manager.removeItem(at:rebuilt.folder) }
        let rebuiltPoints = try rebuilt.load()
        precondition(rebuiltPoints.count == 2*(16*6-1))
        precondition(rebuiltPoints.allSatisfy { $0.p.z == -1 && $0.p.y>0 && $0.rgb.x != 60 })
        options.highestConfidence = true
        options.objectMask = false
        let full = try project.rebuild(options) { _ in }
        defer { try? manager.removeItem(at:full.folder) }
        precondition(full.count == 16*6+16*12-1)
        let keep = try full.selectedFrames(limit:20)
        let retained = try full.fittingPixels(keep[0],keep[0].header())
        precondition(keep.map(\.id) == [1,3] && full.usedFrameCount == 2)
        precondition(retained[8*160+7]==0 && retained[8*161+7]==2)
        let copies = directory.appendingPathComponent("Selected.raumscan")
        try ProjectBackup.write(full,to:copies)
        let imported = try ProjectBackup.readArchive(copies)
        defer { try? manager.removeItem(at:imported.folder) }
        let restoredSelection = try imported.selectedFrames(limit:3)
        precondition(restoredSelection.map(\.id)==[1,3] && imported.useFrameMasks==false && imported.highConfidenceOnly==true)
        let first = try frames[0].header()
        precondition(first.point(at:0,z:5)==nil && first.point(at:70,z:.nan)==nil)
        let path = directory.appendingPathComponent("Images.zip")
        var sample=project
        sample.crop=Bounds(low:V(-1,-1,-2),high:V(4,1,-0.5))
        try sample.exportRGBD(to:directory.appendingPathComponent("RGBD.zip"),skipping:[2]){_ in}
        let inputRaster=try DepthRaster(first,project.fittingPixels(frames[0],first))
        precondition(inputRaster.valid==95 && inputRaster.confidence[11]==0 && inputRaster.confidence[12+11]==2)
        let shaded=inputRaster.shaded()
        precondition(shaded.count==192 && shaded[11]==0 && shaded[12+11]>0)
        let none=directory.appendingPathComponent("EmptyRGBD.zip")
        sample.crop=Bounds(low:V.zero,high:V.zero)
        let failed:Void?=try? sample.exportRGBD(to:none,skipping:[]){_ in}
        precondition(failed==nil && !manager.fileExists(atPath:none.path))
        try project.exportImages(to:path,withDepth:true) { _ in }
        try project.exportImages(to:directory.appendingPathComponent("Plain.zip"),withDepth:false,skipping:[3]) { _ in }
        try ProjectBackup.write(project,to:archive)
        try ProjectBackup.readArchive(archive,comparing:project)
        let shelfRoot=directory.appendingPathComponent("shelf")
        try manager.createDirectory(at:shelfRoot,withIntermediateDirectories:true)
        let shared=shelfRoot.appendingPathComponent("shared.raumscan")
        try ProjectBackup.writeVisible([pts[1]],voxel:0.01,to:shared)
        let sheet=try ProjectBackup.inspect(shared)
        let privateBytes=try Data(contentsOf:shared)
        precondition(sheet.name=="Geteilte Punktwolke" && sheet.frameCount==0 && sheet.id != project.id)
        precondition(sheet.extent.low==pts[1].p && sheet.extent.high==pts[1].p)
        precondition(sheet.sections==nil && sheet.measurements==nil && sheet.location==nil)
        for text in ["49.432198","Grundriss","Span","Lab",project.id.uuidString] {
            precondition(privateBytes.range(of:Data(text.utf8))==nil)
        }
        let publicCopy=try ProjectBackup.readArchive(shared)
        defer {try? manager.removeItem(at:publicCopy.folder)}
        let isolated=try publicCopy.load()
        precondition(isolated.count==1 && isolated[0].rgb==pts[1].rgb && publicCopy.id != sheet.id)
        precondition((try? ProjectBackup.writeVisible([],voxel:nil,to:shared))==nil)
        let validURL=try BackupEntry.file("shared.raumscan",in:shelfRoot)
        precondition(validURL.path==shared.path && BackupEntry.isDocument(validURL))
        precondition(!BackupEntry.isDocument(URL(string:"https://invalid.invalid/test.raumscan")!))
        try manager.copyItem(at:old,to:shelfRoot.appendingPathComponent("old.RAUMSCAN"))
        try manager.copyItem(at:archive,to:shelfRoot.appendingPathComponent("new.raumscan"))
        try manager.createDirectory(at:shelfRoot.appendingPathComponent("Folder.raumscan"),withIntermediateDirectories:true)
        try manager.createSymbolicLink(at:shelfRoot.appendingPathComponent("link.raumscan"),withDestinationURL:archive)
        for name in ["bad.raumscan",".hidden.raumscan","unrelated.mp4"] {
            try Data("invalid".utf8).write(to:shelfRoot.appendingPathComponent(name))
        }
        let shelf=try BackupEntry.list(shelfRoot)
        precondition(shelf.count==4 && shelf.filter(\.canRestore).count==3)
        precondition(shelf.first(where:{$0.id=="new.raumscan"})?.images==project.frameCount)
        precondition(shelf.first(where:{$0.id=="old.RAUMSCAN"})?.points==2)
        for name in ["../test.raumscan","/test.raumscan","link.raumscan",".hidden.raumscan","unrelated.mp4","Folder.raumscan"] {
            precondition((try? BackupEntry.file(name,in:shelfRoot))==nil)
        }
        precondition(BackupEntry.separate(archive,from:shelfRoot))
        precondition(!BackupEntry.separate(shared,from:shelfRoot))
        let alias=directory.appendingPathComponent("shelf-link")
        try manager.createSymbolicLink(at:alias,withDestinationURL:shelfRoot)
        precondition(!BackupEntry.separate(alias.appendingPathComponent("shared.raumscan"),from:shelfRoot))
        var changed=project
        changed.favorite=true
        precondition((try? ProjectBackup.readArchive(archive,comparing:changed))==nil)
        print("Point-only privacy, archive headers old and new, changed metadata, link and folder containment OK")
        let restored = try ProjectBackup.readArchive(archive)
        defer { try? manager.removeItem(at:restored.folder) }
        let restoredFiles = try restored.frames()
        let restoredCloud = try restored.load()
        precondition(restored.id != project.id && restoredFiles.count==3 && restoredCloud[1].p==pts[1].p)
        let corrupted = directory.appendingPathComponent("broken.raumscan")
        let bytes = try Data(contentsOf:archive)
        for cut in [1,8,64,bytes.count-1,bytes.count,bytes.count+1] {
            var broken = Data(bytes.prefix(cut))
            if cut==bytes.count { broken[cut-3] ^= 128 }
            if cut>bytes.count { broken.append(20) }
            try broken.write(to:corrupted)
            let reading = try? ProjectBackup.readArchive(corrupted)
            precondition(reading==nil)
        }
        try manager.removeItem(at:project.folder)
        let afterRemoval = try Data(contentsOf:rebuilt.frame(1).photo)
        precondition(afterRemoval == Data("Image1".utf8))
        print("Independent rebuild, mask, selection, clipping, validation, legacy and RGB-D backups OK")
    }
}
