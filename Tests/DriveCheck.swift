import Foundation

func testDrive(_ directory:URL) throws {
    let a=Point(p:V(-2.35,1.2,-4.5),rgb:SIMD3(213,22,44))
    let b=Point(p:V(1.05,3,0.3),rgb:SIMD3(18,156,210))
    let c=Point(p:V(0,2,0),rgb:SIMD3(22,25,26))
    let extent=Bounds(low:a.p,high:b.p)
    var doc=Project(name:"PRIVATER_TITEL",location:Fix(latitude:49.432198,longitude:10.123789,accuracy:3,time:Date()),
                    extent:extent,crop:extent,count:3,voxelSize:0.02,maxRange:4.7,frameCount:0,labels:["PRIVATE_INFO"])
    let fm=FileManager.default
    defer {try? fm.removeItem(at:doc.folder)}
    let sample=DrivePackage.ply([a,b])
    let suffix=sample.suffix(30)
    let binary=suffix.withUnsafeBytes {buf in
        (0..<3).map {Float(bitPattern:UInt32(littleEndian:buf.loadUnaligned(fromByteOffset:$0*4,as:UInt32.self)))}
    }
    precondition(binary==[a.p.x,-a.p.z,a.p.y] && suffix.suffix(3)==Data([18,156,210]))
    precondition(String(decoding:sample.dropLast(30),as:UTF8.self).hasSuffix("end_header\n"))
    let rendered=try DrivePreview.render([a,b,c],size:140,voxel:0.02)
    precondition(rendered.count==284*140*4 && rendered.contains(213) && rendered.contains(156))
    var trace=CaptureLog(build:123,direct:false)
    for i in 0..<124567 {
        trace.observe(seconds:Double(i)/5,tracked:i%35 != 0,dark:i%3==0,gray:false,lost:i%35==0)
        trace.integrated(ar:true,hot:false,empty:false,full:false,points:3)
    }
    precondition(trace.valid && trace.windows.count<=120 && trace.windows.reduce(0,{$0+$1.tracked+$1.untracked})==124567)
    doc.captureLog=trace
    doc.prepareVersions(pitch:0.012,faces:3072)
    try doc.save([a,b,c])
    var detached=doc
    detached.id=UUID()
    let only=try DrivePackage.prepare(detached,contents:.log)
    defer {only.remove()}
    precondition(only.files.count==1 && only.files[0].pathExtension=="json")
    let log=try Data(contentsOf:only.files[0])
    let body=String(decoding:log,as:UTF8.self)
    for value in [detached.id.uuidString,doc.id.uuidString,"PRIVAT","49.432198","10.123789","latitude","-2.35","cameraToScan","file://","/Documents/"] {
        precondition(!body.contains(value))
    }
    let report=try JSONDecoder().decode(DriveReport.self,from:log)
    precondition(report.pointCount==3 && report.capture==trace && log.count<90_000)
    let full=try DrivePackage.prepare(doc,contents:.full)
    defer {full.remove()}
    precondition(full.files.count==1 && full.files[0].pathExtension=="raumscan")
    let packet=try DrivePackage.prepare(doc,contents:.development)
    defer {packet.remove()}
    let root=directory.appendingPathComponent("Drive")
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let exports=try packet.destinations(in:root,project:doc)
    precondition(exports.count==2)
    for (file,target) in exports {try fm.copyItem(at:file,to:target)}
    let names=try BackupEntry.list(root)
    precondition(names.count==1 && names[0].name==doc.name)
    let restored=try ProjectBackup.readArchive(exports[0].1)
    defer {try? fm.removeItem(at:restored.folder)}
    precondition(restored.captureLog==trace && restored.currentVersion==doc.currentVersion)
    precondition((try? packet.destinations(in:doc.folder,project:doc))==nil)
    try fm.removeItem(at:exports[1].1)
    try fm.createSymbolicLink(at:exports[1].1,withDestinationURL:doc.folder.appendingPathComponent("project.json"))
    precondition((try? packet.destinations(in:root,project:doc))==nil)
    print("Drive · archive verified and restored · two projections · binary PLY · 124567 samples in \(trace.windows.count) windows · private fields absent in \(body.utf8.count)-byte log")
}
