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
    var feed=FeedHealth(started:456789)
    let waiting=SensorReport(feed,reason:.permission,direct:false,needsMotion:false,now:456798,includeHistory:true)
    precondition(waiting.readings.isEmpty && waiting.lastFrameMS==nil && waiting.elapsedMS==9000)
    for i in 0..<126 {
        let signal=i<120
        feed.receive(at:456789+Double(i)/2,width:signal ? 32:0,height:signal ? 24:0,valid:signal ? 431:0,
                     dim:!signal,grayscale:!signal,tracking:signal ? "ARKit":"PRIVATE_TRACKING",
                     inertial:true,calibration:signal ? "ARKit":"PRIVATE_CAMERA",keepHistory:true)
    }
    let reportTime=456852.0
    let snapshot=SensorReport(feed,reason:.noMap,direct:false,needsMotion:false,now:reportTime,includeHistory:true)
    precondition(snapshot.readings.count==60 && snapshot.readings.last?.tracking == .waiting &&
                 snapshot.lastGoodMS==3500 && snapshot.lastFrameMS==500 && snapshot.reason == .noMap)
    let hidden=SensorReport(feed,reason:.noMap,direct:false,needsMotion:false,now:reportTime,includeHistory:false)
    precondition(hidden.readings.count==1 && hidden.lastGoodMS==nil)
    let stopped=SensorReport(feed,reason:.stopped,direct:false,needsMotion:false,now:reportTime+35,includeHistory:true)
    precondition(stopped.readings.isEmpty && stopped.lastFrameMS==35500)
    let packetWithoutProject=try DrivePackage.sensor(snapshot)
    defer {packetWithoutProject.remove()}
    precondition(packetWithoutProject.files.count==1 && packetWithoutProject.files[0].pathExtension=="json")
    let diagnostic=try Data(contentsOf:packetWithoutProject.files[0])
    let readable=String(decoding:diagnostic,as:UTF8.self)
    for danger in ["PRIVATE","456789","latitude","cameraToScan","file://","/Documents/","location"] {
        precondition(!readable.contains(danger))
    }
    precondition(diagnostic.count<60000)
    try diagnostic.write(to:directory.appendingPathComponent("Sensor.json"))
    feed.receive(at:456852,width:0,height:0,valid:0,dim:true,grayscale:true,tracking:"",inertial:false,
                 calibration:"",keepHistory:false)
    precondition(feed.readings.isEmpty)
    print("Sensor · no project, bounded relative times, missing depth, stalled stream, history off and privacy OK")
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
        trace.matched(samples:200,confirmed:158,retired:i%8==0 ? 1:0,pairs:240,overlap:0.72,
                      applied:i%3==0,before:0.014,after:0.003,shift:0.0075,turn:0.013)
    }
    precondition(trace.valid && trace.windows.count<=120 && trace.windows.reduce(0,{$0+$1.tracked+$1.untracked})==124567)
    var sum=CaptureLog.Alignment()
    for window in trace.windows {sum.combine(window.alignment!)}
    precondition(sum.valid && sum.matchedFrames==124567 && sum.adjustments==41523)
    precondition(sum.residualBeforeMicrons==14000*41523 && sum.residualAfterMicrons==3000*41523)
    precondition(sum.confirmed==158*124567 && sum.maxShiftMicrons==7500 && sum.overlapPermilleSum==720*124567)
    var broken=trace
    broken.windows[0].alignment?.confirmed=Int.max
    precondition(!broken.valid)
    var legacy=trace
    for i in legacy.windows.indices {legacy.windows[i].alignment=nil}
    let oldTrace=try JSONDecoder().decode(CaptureLog.self,from:JSONEncoder().encode(legacy))
    precondition(oldTrace.valid && oldTrace==legacy)
    doc.captureLog=trace
    doc.prepareVersions(pitch:0.012,faces:3072)
    try doc.save([a,b,c])
    let suite="test-drive-"+UUID().uuidString
    let prefs=UserDefaults(suiteName:suite)!
    defer {prefs.removePersistentDomain(forName:suite)}
    var pending=DriveOutbox()
    let old=pending.record(doc.id,diagnostics:true)
    pending.persist(to:prefs)
    var resumed=DriveOutbox.read(from:prefs)
    let fresh=resumed.record(doc.id,diagnostics:false)
    let other=resumed.record(UUID(),diagnostics:true)
    precondition(!resumed.finish(old) && resumed.pending(doc.id))
    precondition(resumed.allows(old,enabled:true,diagnostics:true)==nil)
    precondition(resumed.allows(fresh,enabled:true,diagnostics:true) == .full)
    precondition(resumed.allows(other,enabled:false,diagnostics:true)==nil)
    precondition(resumed.allows(other,enabled:true,diagnostics:true) == .development)
    precondition(resumed.allows(other,enabled:true,diagnostics:false) == .full)
    resumed.omitDiagnostics()
    precondition(!resumed.finish(other) && resumed.requests.allSatisfy{!$0.diagnostics})
    resumed.persist(to:prefs)
    let reloaded=DriveOutbox.read(from:prefs)
    precondition(reloaded==resumed && reloaded.requests.count==2)
    var changed=doc
    changed.name="LATEST_PRIVATE_TEST_NAME"
    try changed.save()
    let current=try fresh.source()
    precondition(current?.name==changed.name && current?.captureLog==trace)
    try doc.save()
    precondition(resumed.finish(fresh))
    resumed.discard(other.projectID)
    resumed.persist(to:prefs)
    precondition(DriveOutbox.read(from:prefs).requests.isEmpty)
    print("Drive queue · superseded request rejected · newest version reopened · new destinations and diagnostic consent isolated")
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
    var cut=doc
    cut.crop=Bounds(low:V(-0.2,0,-0.2),high:b.p)
    cut.versions=nil
    cut.selectedVersion=nil
    let compact=try DrivePackage.prepare(cut,contents:.compact)
    defer {compact.remove()}
    precondition(compact.files.map(\.pathExtension)==["json","ply"])
    let visibleCloud=try Data(contentsOf:compact.files[1])
    precondition(visibleCloud==DrivePackage.ply([b,c]))
    let preview=compact.files[0].deletingPathExtension().appendingPathExtension("jpg")
    try Data("TEST PREVIEW".utf8).write(to:preview)
    let components=DrivePackage(directory:compact.directory,files:[compact.files[0],preview,compact.files[1]])
    print("Drive · building compact archive")
    let packed=try components.compactArchive()
    precondition(packed.files.count==1 && packed.files[0].pathExtension=="zip")
    try fm.copyItem(at:packed.files[0],to:directory.appendingPathComponent("Drive.zip"))
    precondition((try? DrivePackage.prepare(doc,contents:.full,singlePacket:true))==nil)
    precondition((try? full.compactArchive())==nil)
    print("Drive · preserved crop and rejected full project input")
    try fm.removeItem(at:preview)
    try fm.createSymbolicLink(at:preview,withDestinationURL:full.files[0])
    precondition((try? components.compactArchive())==nil)
    let protected=directory.appendingPathComponent("check-link.zip")
    guard let writer=rsBeginZip(protected.path) else {throw RecordIssue.corrupt}
    defer {rsFreeZip(writer)}
    precondition(rsAddFile(writer,"Ansichten.jpg",preview.path,0)==0)
    print("Drive · rejected replaced preview in both Swift and C++")
    let work=directory.appendingPathComponent("Drive-"+UUID().uuidString)
    let unknown=directory.appendingPathComponent("Drive-Private")
    for folder in [work,unknown] {try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
    DrivePackage.discardStaleStaging(in:directory)
    precondition(fm.fileExists(atPath:work.path))
    DrivePackage.discardStaleStaging(in:directory,now:Date().addingTimeInterval(90000))
    precondition(!fm.fileExists(atPath:work.path) && fm.fileExists(atPath:unknown.path))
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
