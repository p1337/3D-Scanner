#if targetEnvironment(simulator) && DEBUG
import ARKit
import SwiftUI

/// Run only on an explicit simulator test launch. Nothing is synthesized on a phone.
enum Fixture {
    static let mode = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--rs-test-") }
        .map { String($0.dropFirst("--rs-test-".count)) }
    static var idleControls:Bool {["advanced","rangePanel","sensorOptions"].contains(mode ?? "")}
    static var scanner:Bool {idleControls || ["depth","darkScan","pivot","liveColor","coverage","finish"].contains(mode ?? "")}
    static func report(_ detail: String, error: Bool = false) {
        guard let mode else { return }
        let name = error ? "error.txt" : mode+".ready"
        try? (detail+"\n").write(to:Project.root.appendingPathComponent(name),atomically:true,encoding:.utf8)
    }

    /// An offset sphere in a rectangular niche. Sensor coordinates are landscape.
    static func sensor(flat: Bool = false, travel: Float = 0) throws -> DepthSnapshot {
        let w = 256, h = 192
        var raw: CVPixelBuffer?
        guard CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_DepthFloat32,nil,&raw) == kCVReturnSuccess, let d = raw,
              CVPixelBufferLockBaseAddress(d,[]) == kCVReturnSuccess else { throw ScanError.empty }
        let step = CVPixelBufferGetBytesPerRow(d)
        let base = CVPixelBufferGetBaseAddress(d)!
        for y in 0..<h {
            for x in 0..<w {
                let u = (Float(x)+0.5-128)/206, v = (Float(y)+0.5-96)/206
                let side: Float = v>0 ? 0.93-travel : 0.93+travel
                let wall = min(3.2,side/max(0.01,abs(v)),1.18/max(0.01,abs(u)))
                let offset = Float(0.09)+travel
                let a = u*u+v*v+1, b: Float = 1.48+0.07*u-offset*v
                let c: Float = 1.48*1.48+0.07*0.07+offset*offset-0.4*0.4
                let discriminant = b*b-a*c
                var z = discriminant < 0 ? wall : (b-sqrt(discriminant))/a
                let box = (Float(1.44)+0.07*travel)/(1-Float(0.07)*v)
                if u>0.28 && abs(v*box+travel+0.1)<0.43 { z = min(z,box) }
                if flat { z = 1.7 }
                base.storeBytes(of:z,toByteOffset:y*step+4*x,as:Float.self)
            }
        }
        CVPixelBufferUnlockBaseAddress(d,[])
        guard let snapshot = DepthSnapshot(depth:d,quality:nil,intrinsics:SIMD4<Float>(206/256,206/192,0.5,0.5)),
              snapshot.value.count > 40_000, snapshot.center != nil else { throw ScanError.empty }
        return snapshot
    }

    static func recovery(_ reference: DepthSnapshot) throws {
        let wall = try sensor(flat:true)
        let tracker = DepthTracker()
        let fixed = matrix_identity_float4x4
        let interrupted=DepthTracker()
        guard interrupted.next(depth:reference,time:1,ar:fixed,motion:nil) != nil else {throw RecordIssue.corrupt}
        interrupted.interrupted()
        var shifted=fixed
        shifted[3].x=0.28
        guard interrupted.next(depth:wall,time:1.04,ar:shifted,motion:nil)==nil,
              let restored=interrupted.next(depth:reference,time:32.3,ar:shifted,motion:nil),
              interrupted.recoveries==1, !restored.viaAR,
              abs(restored.camera[3].x)<0.001,
              let next=interrupted.next(depth:reference,time:32.4,ar:shifted,motion:nil),
              next.viaAR,abs(next.camera[3].x)<0.001 else {throw RecordIssue.corrupt}
        guard reference.supportsTracking,!wall.supportsTracking,
              tracker.next(depth:reference,time:1,ar:fixed,motion:nil)?.viaAR == true,
              tracker.next(depth:wall,time:1.26,ar:fixed,motion:nil)?.viaAR == true,
              tracker.next(depth:wall,time:1.31,ar:nil,motion:nil)==nil,
              let recovered = tracker.next(depth:reference,time:1.61,ar:nil,motion:nil),
              tracker.recoveries==1,recovered.alignment != nil,
              simd_length(recovered.camera[3]-SIMD4<Float>(0,0,0,1))<0.001,
              tracker.next(depth:reference,time:1.65,ar:nil,motion:nil) != nil
              else { throw RecordIssue.corrupt }
    }

    static func photos() throws -> Project {
        let project = try self.project()
        let depth = try sensor()
        let scan = Project(name:"Testaufnahmen",extent:project.extent,crop:project.crop,count:project.count)
        try scan.save(try project.load())
        let w = 640, h = 480
        var color: CVPixelBuffer?
        guard CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
               [kCVPixelBufferIOSurfacePropertiesKey:[:] as NSDictionary] as CFDictionary,&color) == kCVReturnSuccess, let color,
              CVPixelBufferLockBaseAddress(color,[]) == kCVReturnSuccess else { throw ScanError.empty }
        let luma = CVPixelBufferGetBaseAddressOfPlane(color,0)!
        let uv = CVPixelBufferGetBaseAddressOfPlane(color,1)!
        let yPitch = CVPixelBufferGetBytesPerRowOfPlane(color,0), uvPitch = CVPixelBufferGetBytesPerRowOfPlane(color,1)
        for y in 0..<h {
            for x in 0..<w {
                let gray = depth.value.gray![(y*depth.height/h)*depth.width+x*depth.width/w]
                luma.storeBytes(of:gray,toByteOffset:y*yPitch+x,as:UInt8.self)
                if x%2==0 && y%2==0 {
                    uv.storeBytes(of:UInt8(128+x/16),toByteOffset:(y/2)*uvPitch+x,as:UInt8.self)
                    uv.storeBytes(of:UInt8(100+y/13),toByteOffset:(y/2)*uvPitch+x+1,as:UInt8.self)
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(color,[])
        var message: String?
        guard let recorder = Recorder(project:scan,frequency:2,report:{ _,warning in message = warning })
            else { throw RecordIssue.encoded }
        let pose = ScanPose(camera:matrix_identity_float4x4,alignment:nil,viaAR:true)
        for i in 1...3 {
            recorder.capture(snapshot:depth,image:i<3 ? color : nil,gray:i==3,
                             pose:pose,time:Double(i),target:nil,mask:nil,hot:false,manual:i==2)
            guard recorder.finish()==i else {
                throw NSError(domain:"Test",code:i,userInfo:[NSLocalizedDescriptionKey:message ?? "No photo"])
            }
        }
        var result = scan
        result.frameCount = 3
        try result.save()
        let frames = try result.frameChoices(result.frames())
        guard frames.count==3,frames[1].manual,frames[1].color,!frames[2].color,
              !frames[0].manual,frames[0].detail>0,frames[2].coverage>0.5 else { throw RecordIssue.corrupt }
        guard let manual = Recorder(project:scan,frequency:0,report:{ _,_ in }) else { throw RecordIssue.corrupt }
        guard !manual.capture(snapshot:depth,image:color,gray:false,pose:pose,time:1,target:nil,mask:nil,hot:false),
              manual.finish()==0 else { throw RecordIssue.corrupt }
        let restored = try result.rebuild(RebuildSettings()) { _ in }
        guard restored.count > 5000 else { throw RecordIssue.corrupt }
        let destination = Project.root.appendingPathComponent("export")
        try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
        try result.exportImages(to:destination.appendingPathComponent("Captured.zip"),withDepth:true) { _ in }
        let backup = destination.appendingPathComponent("Recorded.raumscan")
        try ProjectBackup.write(result,to:backup)
        try ProjectBackup.readArchive(backup,comparing:result)
        let copy = try ProjectBackup.readArchive(backup)
        guard copy.frameCount==3 else { throw RecordIssue.corrupt }
        let model = try ScanModel(fusing:restored.load(),project:restored) { _ in }
        guard model.fusedViews==3, model.triangles>2000 else { throw RecordIssue.corrupt }
        report("TSDF \(model.triangles) triangles · iOS RGB-D · \(restored.count) reprojected samples · 2 JPG + 1 PNG · ZIP + backup")
        return result
    }

    static func signPhoto() throws -> Project {
        // A generated door sign with a registered, fronto-parallel 1.65 m
        // depth plane exercises the real OCR pipeline without personal images.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let photo = UIGraphicsImageRenderer(size:CGSize(width:960,height:1280),format:format).image { c in
            UIColor(white:0.76,alpha:1).setFill()
            c.fill(CGRect(x:0,y:0,width:960,height:1280))
            UIColor.white.setFill()
            UIBezierPath(roundedRect:CGRect(x:100,y:355,width:760,height:570),cornerRadius:24).fill()
            UIColor(red:0.04,green:0.19,blue:0.27,alpha:1).setFill()
            c.fill(CGRect(x:100,y:414,width:760,height:214))
            ("Raum 217" as NSString).draw(at:CGPoint(x:187,y:448),
                withAttributes:[.font:UIFont.boldSystemFont(ofSize:124),.foregroundColor:UIColor.white])
            ("Werkstatt" as NSString).draw(at:CGPoint(x:205,y:686),
                withAttributes:[.font:UIFont.systemFont(ofSize:117,weight:.medium),.foregroundColor:UIColor.black])
        }
        // Landscape camera basis of an upright iPhone. Use the same image
        // for the project colors, the RGB-D payload and OCR.
        let m: [Float] = [0,-1,0,0,1,0,0,0,0,0,1,0,0,0,0,1]
        var rgba = [UInt8](repeating:0,count:192*256*4)
        try rgba.withUnsafeMutableBytes { raw in
            guard let cg = photo.cgImage, let context = CGContext(data:raw.baseAddress,width:192,height:256,
                    bitsPerComponent:8,bytesPerRow:192*4,space:CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {throw RecordIssue.corrupt}
            context.interpolationQuality = .high
            context.draw(cg,in:CGRect(x:0,y:0,width:192,height:256))
        }
        let h = FrameHeader(width:256,height:192,imageWidth:960,imageHeight:1280,
                intrinsics:SIMD4<Float>(0.88,1.17333,0.5,0.5),cameraToScan:m,seconds:0,viaAR:true,
                hasImage:true,gray:false,masked:false,overlap:nil,target:nil)
        var bounds = Bounds()
        var cloud = [Point]()
        var data = Data(count:h.payloadSize)
        data.withUnsafeMutableBytes { raw in
            let bytes: UnsafeMutableRawBufferPointer = raw
            for i in 0..<h.width*h.height {
                let p = h.point(at:i,z:1.65)!
                let k = ((i%h.width)*h.height + h.height-1-i/h.width)*4
                let color = SIMD3(rgba[k],rgba[k+1],rgba[k+2])
                cloud.append(Point(p:p,rgb:color))
                bounds.add(p)
                bytes.storeBytes(of:Float(1.65).bitPattern.littleEndian,toByteOffset:i*8,as:UInt32.self)
                bytes[i*8+4] = color.x
                bytes[i*8+5] = color.y
                bytes[i*8+6] = color.z
                bytes[i*8+7] = 2
            }
        }
        let project = Project(name:"Werkstatt · Simulation",extent:bounds,crop:bounds,count:cloud.count,frameCount:1)
        try project.save(cloud)
        try project.frame(1).save(header:h,pixels:data,image:photo.jpegData(compressionQuality:0.96)!)
        return project
    }

    static func review(_ photo: inout PrivacyPhoto) throws {
        let n = photo.automatic.count
        photo.automatic = []
        let dir = Project.root.appendingPathComponent("export")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let url = dir.appendingPathComponent("Reviewed.zip")
        let bytes = try Data(contentsOf:photo.source.photo)
        let size = CGSize(width:480,height:640)
        guard let block = PrivacyPhoto.area(from:CGPoint(x:414,y:309),to:CGPoint(x:66,y:214),size:size),
              PrivacyPhoto.area(from:.zero,to:CGPoint(x:2,y:200),size:size)==nil else {throw RecordIssue.corrupt}
        photo.manual = [block]
        photo.reviewed = true
        photo.removeCover(at:CGPoint(x:0.5,y:0.405))
        guard photo.manual.isEmpty,!photo.reviewed else {throw RecordIssue.corrupt}
        do {
            try PrivacyPhoto.write([photo],to:url) {_ in }
            throw RecordIssue.corrupt
        } catch RecordIssue.missing {}
        photo.manual = [block]
        photo.reviewed = true
        try PrivacyPhoto.write([photo],to:url) {_ in }
        guard try Data(contentsOf:photo.source.photo)==bytes else {throw RecordIssue.corrupt}
        report("Privacy ZIP · original unchanged · unreviewed rejected · manual mask applied · \(n) automatic candidates · partial \(photo.incomplete)")
    }

    static func project() throws -> Project {
        if let old = try Project.list().first(where:{ $0.name=="Vase · Simulation" }) { return old }
        let cloud = Cloud(voxel:0.004)
        for y in 0...105 {
            let t = Float(y)/105
            let radius = 0.102 + 0.058*sin(2*Float.pi*t-0.22)+0.034*pow(t,9)
            for x in 0..<232 {
                let angle = Float(x)*2*Float.pi/232
                let p = V(radius*cos(angle),t*0.40-0.2,radius*sin(angle)-0.8)
                let l = 0.8+0.2*cos(angle-1.6)
                let hue: V = t > 0.60 && t < 0.93 ? V(44,188,183) : V(240,136,82)
                cloud.insert(p,color:SIMD3<UInt8>(hue*l))
            }
        }
        let project = Project(name:"Vase · Simulation",extent:cloud.extent,crop:cloud.extent,
                              count:cloud.points.count,radius:0.5,voxelSize:0.004)
        try project.save(cloud.points)
        return project
    }
}

struct SimulatorHarness: View {
    @StateObject private var storage = Storage()
    @State private var test: Project?
    @State private var points = [Point]()
    @State private var findings: PhotoMatch?
    @State private var photoSurvey = Survey()
    @State private var photoItems = [FrameItem]()
    @State private var baked: ScanModel?
    @State private var edited:ProcessedMesh?
    @State private var measurement = ""
    @State private var message = "Testdaten werden angelegt"
    var body: some View {
        Group {
            if Fixture.scanner {ScannerHome()}
            else if Fixture.mode=="backupSettings" {
                BackupSettings(storage:storage).onAppear {
                    Fixture.report("Backup selector · Google Drive and iCloud separately")
                }
            }
            else if Fixture.mode=="driveSettings" {
                NavigationStack {
                    DriveSettings(storage:storage).onAppear {
                        Fixture.report("Drive options · import · local statistics")
                    }
                }
            }
            else if Fixture.mode=="palette" {
                NavigationStack {
                    Form {
                        Section("Darstellung") {PaletteControls()}
                        Section("Vorschau") {
                            ForEach(ScanPalette.allCases,id:\.self) { shade in
                                Button {} label:{Label(shade.rawValue,systemImage:"square.and.arrow.up").frame(maxWidth:.infinity)}
                                    .primaryControl().controlSize(.large).environment(\.scanPalette,shade)
                            }
                        }
                    }.navigationTitle("Akzentfarbe")
                }.onAppear {Fixture.report("Appearance · \(ScanPalette.allCases.count) colors · default \(ScanPalette.deep.rawValue)")}
            }
            else if Fixture.mode == "coverMesh" {CoverExample()}
            else if Fixture.mode == "shelf" { ShelfExample() }
            else if Fixture.mode == "help" { DiagnosticExample() }
            else if let test {
                switch Fixture.mode {
                case "drivePack": DriveSheet(storage:storage,project:test)
                case "placement","modelFallback":
                    PlacementStudio(project:.constant(test),points:points,model:baked,didSave:{})
                case "processing":
                    ModelStudio(project:.constant(test),points:points,source:baked,onApply:{_,_ in},fixture:edited)
                case "quickResult","fullModel","firstModel","printOptions","toolDrawer","focus","timeline","restoreStep","refit","steps": NavigationStack {Editor(project:test,buildMesh:true)}
                case "axes": OrientationStudio(project:.constant(test),points:points,didSave:{})
                case "faces": FaceExample(points:points,bounds:test.extent)
                case "cutout": CutoutStudio(project:.constant(test),points:points)
                case "box","plane","ball","brush": ClipStudio(project:.constant(test),points:points,didSave:{})
                case "cleanup": CleanupStudio(project:.constant(test),points:points)
                case "inspection": DeviationStudio(project:test,points:points)
                case "plan": PlanStudio(project:.constant(test),points:points)
                case "roomModel":
                    if let s = test.sections?.first {
                        RoomStudio(project:test,points:points,trace:PlanTrace(marks:s.marks,closed:s.closed),profile:s.room) { _ in }
                    }
                case "survey":
                    SurveyStudio(project:.constant(test),points:points,model:nil,initial:test.measurements?.first,
                                 angle:.top,style:.elevation)
                case "flight","studio":
                    if let baked { FilmStudio(project:.constant(test),points:points,surface:baked) }
                    else { ProgressView("Kamerafahrt wird berechnet") }
                case "photoModel","movieFull":
                    if let baked {
                        VStack(spacing:18) {
                            Text("Fototextur").font(.title.bold())
                            Viewer(points:points,bounds:test.crop,model:baked,measurement:$measurement)
                            Label("\(baked.photoCount) Fotos · \(baked.photoCoverage) % der Dreiecke",systemImage:"photo.stack.fill")
                                .font(.subheadline.monospacedDigit()).foregroundStyle(Color.accentColor)
                        }
                    } else { ProgressView("Textur erstellen …") }
                case "print","colorPrint","printSection":
                    let plan=PrintSettings(height:110,stand:Fixture.mode != "print",detail:2)
                    PrintStudio(job:PrintJob(points:points,crop:test.crop,settings:plan),voxel:test.voxelSize ?? 0.004)
                case "projects": Library()
                case "driveProjects": NavigationStack {DriveProjects(storage:storage)}
                case "splats": SplatStudio(points:points,project:test)
                case "metric":
                    if !photoItems.isEmpty {
                        NavigationStack {
                            ImageInspector(project:.constant(test),files:photoItems,settings:.constant(RebuildSettings()),
                                           remember:{_ in},index:0)
                        }
                    }
                case "photoMeasure":
                    if !photoItems.isEmpty {
                        NavigationStack { PhotoMeasure(project:.constant(test),files:photoItems,start:0,initial:photoSurvey) }
                    }
                case "privacy":
                    if !photoItems.isEmpty { PrivacyStudio(files:photoItems) }
                case "vision":
                    if let findings {
                        NavigationStack { FindingsView(project:.constant(test),match:findings) }
                    } else { ProgressView("Lokale Bilderkennung") }
                case "photos": Gallery(project:.constant(test))
                default: NavigationStack { Editor(project:test) }
                }
            } else { ProgressView(message) }
        }.environmentObject(storage).preferredColorScheme(.dark).scanTheme()
        .task {
            guard Fixture.mode != "backupSettings" && Fixture.mode != "driveSettings" && Fixture.mode != "palette" && Fixture.mode != "coverMesh" && Fixture.mode != "shelf" && Fixture.mode != "help" && !Fixture.scanner else { return }
            do {
                let project: Project
                if Fixture.mode=="drivePack" {
                    let result=try await Task.detached(priority:.userInitiated) {try Fixture.driveDemo()}.value
                    test=result.0
                    Fixture.report(result.1)
                    return
                }
                if Fixture.mode=="driveProjects" {
                    test=try Fixture.project()
                    return
                }
                if Fixture.mode=="refit" {
                    test=try PracticeRoom.create()
                    return
                }
                if ["quickResult","fullModel","firstModel","printOptions","toolDrawer","focus","timeline","restoreStep","steps"].contains(Fixture.mode ?? "") {
                    test=try await Practice.open(reusing:[])
                    return
                }
                if Fixture.mode=="modelFallback" {
                    let source=try await Practice.open(reusing:[])
                    let samples=try source.load()
                    let result=try await Task.detached {
                        var local=source
                        local.cleanedGeometry=true
                        let model=try FinalReconstruction.build(local,points:samples,paint:false){_,_ in}
                        let other=samples.map {Point(p:$0.p+V(0.8,0,0),rgb:$0.rgb)}
                        let complete=try FinalReconstruction.coverage(model.model,samples)
                        let both=try FinalReconstruction.coverage(model.model,samples+other)
                        guard complete>0.88,both<0.6,!model.recipe.fusion,
                              model.model.fusedViews==0,model.model.photoCount==0 else {throw RecordIssue.corrupt}
                        return (model.model,"Point fallback · cleaned scan retains \(model.model.triangles) faces · coverage \(complete) vs partial \(both)")
                    }.value
                    baked=result.0
                    points=samples
                    test=source
                    Fixture.report(result.1)
                    return
                }
                if Fixture.mode=="placement" {
                    let source=try await Practice.open(reusing:[])
                    let samples=try source.load()
                    let pose=Placement(pivot:source.crop.center,turns:V(12,-5,28),shift:V(1.2,0.3,-1.5),factor:1.75)
                    let final=try pose.aligned(samples,center:true,ground:true)
                    let copy=try source.placed(final,points:samples)
                    let result=try copy.load()
                    guard result.count==samples.count,copy.frameCount==28,
                          abs(copy.extent.low.y)<0.00001,hypot(copy.extent.center.x,copy.extent.center.z)<0.00001 else {throw RecordIssue.corrupt}
                    for i in [1,6,12,23,28] {
                        let a=try source.frame(i).header(),b=try copy.frame(i).header()
                        guard let original=a.point(at:54,z:1.2),let changed=b.point(at:54,z:1.2),
                              simd_distance(final.image(original),changed*1.75)<0.00001 else {throw RecordIssue.corrupt}
                    }
                    baked=try ScanModel(samples,voxel:source.voxelSize ?? 0.01)
                    points=samples
                    test=source
                    Fixture.report("Position · full XYZ rotation · scale 175 % · XY centre · lowest point · 28 image poses")
                    return
                }
                if Fixture.mode=="processing" {
                    let source=try await Practice.open(reusing:[])
                    let samples=try source.load()
                    let output=try await Task.detached {try Fixture.process(source,samples)}.value
                    baked=output.0
                    edited=output.1
                    points=samples
                    test=source
                    Fixture.report(output.2)
                    return
                }
                if Fixture.mode=="axes" {
                    let example=try await Task.detached {try Fixture.testOrientation()}.value
                    points=try example.displayPoints()
                    test=example
                    return
                }
                if Fixture.mode=="faces" {
                    let example=try await Task.detached{try Fixture.testFaces()}.value
                    points=try example.displayPoints()
                    test=example
                    Fixture.report("Ray selection through front plane · measured and legacy normals OK")
                    return
                }
                if Fixture.mode=="metric" {
                    let source=try await Practice.open(reusing:[])
                    let dark=try Fixture.metric(source)
                    test=dark
                    photoItems=try dark.frames()
                    let info=try await Task.detached{try Fixture.checkMetric(source,dark)}.value
                    Fixture.report(info)
                    return
                }
                if Fixture.mode=="photos" { project = try Fixture.photos() }
                else if Fixture.mode=="vision" || Fixture.mode=="privacy" { project = try Fixture.signPhoto() }
                else if Fixture.mode=="roomModel" {
                    var example = try PracticeRoom.create()
                    let path = PlanTrace(marks:[XY(-2.4,-0.9),XY(2.8,-0.9),XY(2.8,2.7),XY(-2.4,2.7)],closed:true)
                    var setup = RoomShape.profile(example.crop)
                    setup.holes = try OpeningFinder.find(RoomShape(path,setup),points:example.load(),spacing:0.02)
                    guard setup.holes.count==2 else { throw BIMIssue.opening }
                    example.sections = [SectionRecord(name:"Atelier",axis:"Z",level:-0.3,width:0.22,minLength:0.35,
                                                      marks:path.marks,closed:true,lines:true,room:setup)]
                    try example.save()
                    project = example
                }
                else if Fixture.mode=="inspection" { project = try PracticeFloor.create() }
                else if Fixture.mode=="plan" { project = try PracticeRoom.create() }
                else if Fixture.mode=="survey" {
                    var room = try PracticeRoom.create()
                    let marks = [V(-2.4,-1.45,0.9),V(2.8,-1.45,0.9),V(2.8,-1.45,-2.7),V(-2.4,-1.45,-2.7)]
                    room.measurements = [MeasureRecord(name:"Atelier",marks:marks,closed:true)]
                    try room.save()
                    project = room
                }
                else if ["practice","box","plane","ball","brush","cleanup","movie","photoModel","movieFull","photoMeasure","colorPrint","print","printSection","flight","studio","cutout"].contains(Fixture.mode ?? "") { project = try await Practice.open(reusing:[]) }
                else { project = try Fixture.project() }
                let p = try project.load()
                points = p
                test = project
                if ["box","plane","ball","brush"].contains(Fixture.mode ?? "") {return}
                if Fixture.mode == "privacy" {
                    photoItems = try project.frames()
                } else if Fixture.mode == "vision" {
                    let result = try await Task.detached {
                        try OnDeviceSearch.run(project.frames(),project:project,limit:8,reading:true,objects:true) { _,_ in }
                    }.value
                    guard let photo = result.images.first,
                          let detected = photo.findings.first(where:{$0.kind == .text && $0.content.contains("217")}),
                          let mark = detected.mark,abs(mark.z+1.65)<0.001 else {
                        let values = result.images.first?.findings.map(\.content).joined(separator:" / ") ?? "none"
                        let failed = result.unavailable.joined(separator:", ")
                        throw NSError(domain:"Test",code:217,userInfo:[NSLocalizedDescriptionKey:
                            "OCR calibration failed. Results \(values). Unavailable \(failed)."])
                    }
                    let directory = Project.root.appendingPathComponent("export")
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                    try ProjectBackup.write(project,to:directory.appendingPathComponent("Werkstatt.raumscan"))
                    findings = photo
                    Fixture.report("Local Vision read 217 at 1.65 m · "+String(photo.findings.count)+" results · unavailable "+result.unavailable.joined(separator:", "))
                } else if Fixture.mode == "photoMeasure" {
                    let frames = try project.frames()
                    let frame = try PhotoDepth(frames[0],projectScale:1)
                    var survey = Survey()
                    for y in [Float(0.32),0.68] {
                        var hit: PhotoDepth.Hit?
                        for dx in [Float(0),0.04,-0.04,0.08,-0.08] {
                            hit = frame.hit(SIMD2(0.5+dx,y))
                            if hit != nil { break }
                        }
                        guard let point = hit?.point,frame.projection(point) != nil,survey.add(point) else { throw RecordIssue.corrupt }
                    }
                    guard survey.total>0.04, survey.total<0.44 else { throw RecordIssue.corrupt }
                    photoSurvey = survey
                    photoItems = frames
                    Fixture.report("Measured two photo taps from real depth records · \(survey.total) m")
                } else if Fixture.mode == "movie" {
                    let model = try ScanModel(p,voxel:project.voxelSize ?? 0.01)
                    let movie = try await Turntable.write(model:model) { _ in }
                    let directory = Project.root.appendingPathComponent("export")
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                    try FileManager.default.copyItem(at:movie,to:directory.appendingPathComponent("Orbit.mp4"))
                    Fixture.report("H.264 native renderer · 48 frames")
                } else if Fixture.mode == "survey" {
                    guard let records = project.measurements,let record = records.first,
                          let area = Survey(record).face,abs(area.area-18.72)<0.001 else { throw RecordIssue.corrupt }
                    let directory = Project.root.appendingPathComponent("export")
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                    try Survey.csv(records).write(to:directory.appendingPathComponent("Atelier.csv"))
                    try Survey.dxf(records).write(to:directory.appendingPathComponent("Atelier.dxf"))
                    Fixture.report("Survey · top orthographic · 18.72 square metres · CSV and DXF")
                } else if Fixture.mode == "roomModel" {
                    guard let section = project.sections?.first, let settings = section.room else { throw BIMIssue.size }
                    let model = try RoomShape(PlanTrace(marks:section.marks,closed:section.closed),settings)
                    let directory = Project.root.appendingPathComponent("export")
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                    try model.writeIFC(to:directory.appendingPathComponent("Atelier-BIM.ifc"),name:project.name)
                    Fixture.report("IFC 4 walls, \(settings.holes.count) openings, \(model.area) m², \(model.volume) m³")
                } else if Fixture.mode == "plan" {
                    let settings = CutSettings(project.crop,voxel:0.02)
                    let sample = try PlanSection(p,settings:settings)
                    var trace = PlanTrace()
                    for point in [XY(-2.4,-0.9),XY(2.8,-0.9),XY(2.8,2.7),XY(-2.4,2.7)] {
                        guard let hit = sample.snap(point,radius:0.12,edges:true),trace.add(hit) else { throw RecordIssue.corrupt }
                    }
                    guard trace.close(),abs((trace.area ?? 0)-18.72)<0.1 else { throw RecordIssue.corrupt }
                    let printout = PlanDrawing(slice:sample,trace:trace,lines:true)
                    let directory = Project.root.appendingPathComponent("export")
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                    for kind in [PlanDrawing.Format.pdf,.png,.flat,.world] {
                        let file = try printout.export(kind,title:project.name)
                        try FileManager.default.copyItem(at:file,to:directory.appendingPathComponent(file.lastPathComponent))
                    }
                    Fixture.report("Section · \(sample.lines.count) lines · \(trace.area ?? 0) m² · PDF, PNG, 2D and 3D DXF")
                } else if Fixture.mode == "cleanup" {
                    var editor = CloudSelection(p)
                    let setup = CleanOptions(voxel:project.voxelSize ?? 0.01)
                    try editor.apply(.erase,seed:p[p.count/2].p,options:setup)
                    guard editor.removed>0 else { throw RecordIssue.corrupt }
                    let clean = try editor.save(project)
                    let reloaded = try clean.load()
                    guard clean.frameCount==28 && reloaded.count<p.count else { throw RecordIssue.corrupt }
                    editor.undo()
                    guard editor.removed==0 else { throw RecordIssue.corrupt }
                    Fixture.report("Eraser, undo, derived project with 28 views · \(reloaded.count) points")
                } else if Fixture.mode=="studio" {
                    let result=try await Fixture.studio(project,p)
                    baked=result
                    Fixture.report("Filmstudio · 4K wide, HD square 86 degrees, custom 3:4, HD scan path 9:16, panorama · \(result.triangles) faces")
                } else if Fixture.mode == "flight" {
                    let result=try await Fixture.flight(project,p)
                    baked=result
                    Fixture.report("Camera path · 28 real transforms · 240 frames 1080x1440 · 60 reverse-trim frames 640x360 · \(result.triangles) faces")
                } else if Fixture.mode == "photoModel" || Fixture.mode == "movieFull" {
                    let model = try ScanModel(fusing:p,project:project) { _ in }
                    let painted = try await Task.detached {
                        let result = try ScanModel(painting:model,project:project) { _ in }
                        guard result.remember(project),
                              let restored = ScanModel.restore(project,points:p),
                              restored.photoCount==result.photoCount,
                              restored.triangles==result.triangles,
                              restored.fusedViews==result.fusedViews else { throw RecordIssue.corrupt }
                        return restored
                    }.value
                    guard painted.photoCoverage>90, painted.photoCount>15 else { throw RecordIssue.corrupt }
                    baked = painted
                    let movie = try await Turntable.write(model:painted) { _ in }
                    let directory = Project.root.appendingPathComponent("export")
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                    try FileManager.default.copyItem(at:movie,to:directory.appendingPathComponent("Textured.mp4"))
                    try FileManager.default.copyItem(at:painted.glb(),to:directory.appendingPathComponent("Textured.glb"))
                    if Fixture.mode == "movieFull" {
                        try FileManager.default.copyItem(at:painted.usdz(),to:directory.appendingPathComponent("Textured.usdz"))
                        try FileManager.default.copyItem(at:painted.obj(),to:directory.appendingPathComponent("Textured.zip"))
                    }
                    Fixture.report("Reopened local photo model · \(painted.photoCount) views · \(painted.photoCoverage) % · GLB and MP4")
                } else if Fixture.mode == "practice" {
                    guard project.frameCount==28 && project.count==23_734 else { throw RecordIssue.corrupt }
                    let model = try ScanModel(fusing:p,project:project) { _ in }
                    guard model.triangles>40_000, model.fusedViews==28 else { throw RecordIssue.corrupt }
                    Fixture.report("Practice project loaded · 28 synthetic views · \(model.triangles) triangles")
                } else if Fixture.mode == "editor" {
                    let model = try ScanModel(p,voxel:project.voxelSize ?? 0.01)
                    let directory = Project.root.appendingPathComponent("export")
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                    for url in try [model.usdz(),model.glb(),model.obj(),project.e57(p)] {
                        try FileManager.default.copyItem(at:url,to:directory.appendingPathComponent(url.lastPathComponent))
                    }
                    try IFCReference.write(model.mesh,to:directory.appendingPathComponent("Vase.ifc"),name:project.name)
                    Fixture.report("Editor, \(p.count) points, \(model.triangles) triangles, E57 + USDZ + GLB + OBJ + IFC4")
                } else if Fixture.mode == "projects" { Fixture.report("Library loaded") }
            } catch {
                message = error.localizedDescription
                if Fixture.mode=="studio" {
                    let url=Project.root.appendingPathComponent("export/movie-progress.txt")
                    let stage=(try? String(contentsOf:url,encoding:.utf8)) ?? "setup"
                    Fixture.report("Filmstudio \(stage): \(error) · \((error as NSError).userInfo)",error:true)
                } else {Fixture.report(String(describing:error),error:true)}
            }
        }
    }
}
#endif
