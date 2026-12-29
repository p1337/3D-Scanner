import SwiftUI
import SceneKit

enum PrintFailure: LocalizedError {
    case empty, export
    var errorDescription: String? {
        switch self {
        case .empty: return "Kein zusammenhängender Körper. Schneide das Motiv enger zu, erfasse weitere Seiten oder erhöhe den Lückenschluss."
        case .export: return "Druckdatei konnte nicht gespeichert werden."
        }
    }
}

extension PrintSettings {
    var plan:RSPrintPlan {
        RSPrintPlan(objectHeightMM:Float(height),baseHeightMM:Float(thickness),
                    baseWidthMM:0,baseShape:stand ? 3:0,detail:Int32(detail),bridge:Int32(bridge))
    }
}

struct PrintJob: Identifiable {
    let id=UUID()
    let points:[Point]
    let crop:Bounds
    let settings:PrintSettings
    var palette:[UInt8]?
    static func height(_ points:[Point])->Double {
        guard let first=points.first else {return 0}
        var low=first.p.y,high=low
        for p in points {low=min(low,p.p.y);high=max(high,p.p.y)}
        return 1000*Double(high-low)
    }
}

final class PrintObject: Identifiable {
    let id = UUID()
    let data: RSPrint
    let materials: PrintMaterials?
    let settings: PrintSettings

    init(points: [Point], spacing: Float, settings: PrintSettings) throws {
        guard settings.valid,!points.isEmpty else {throw PrintFailure.empty}
        self.settings = settings
        var xyz = [Float]()
        xyz.reserveCapacity(points.count*3)
        for value in points {
            xyz.append(value.p.x)
            xyz.append(value.p.y)
            xyz.append(value.p.z)
        }
        let result: RSPrint
        if settings.colors>0 {
            var rgb = [UInt8]()
            rgb.reserveCapacity(points.count*3)
            for p in points {rgb.append(p.rgb.x);rgb.append(p.rgb.y);rgb.append(p.rgb.z)}
            if settings.stand {
                result=rsPrintableFitted(xyz,rgb,Int32(points.count),spacing,settings.plan,
                                         Int32(settings.colors),Float(settings.factor))
            } else {
                result=rsPrintableRGB(xyz,rgb,Int32(points.count),spacing,settings.plan,Int32(settings.colors))
            }
        } else if settings.stand {
            result=rsPrintableFitted(xyz,nil,Int32(points.count),spacing,settings.plan,0,Float(settings.factor))
        } else {
            result = rsPrintable(xyz,Int32(points.count),spacing,settings.plan)
        }
        guard result.closed==1,result.surface.owner != nil,result.volumeCM3>0,
              abs(result.heightMM-Float(settings.totalHeight))<0.051,
              settings.stand ? result.baseWidthMM>0:result.baseWidthMM==0 else {
            if result.surface.owner != nil {rsFreePrint(result)}
            throw PrintFailure.empty
        }
        let mapped = PrintMaterials(result)
        guard settings.colors==0 || mapped != nil else {
            rsFreePrint(result)
            throw PrintFailure.export
        }
        self.materials = mapped
        self.data = result
    }
    deinit { rsFreePrint(data) }

    var standInfo:RSStandInfo {rsPrintStandInfo(data)}
    var minimumFactor:Double {
        let info=standInfo
        guard info.shadowMM>0 else {return 0.5}
        return min(2.45,max(0.5,ceil(Double(info.minimumMM/info.shadowMM)*20)/20))
    }
    func diameter(for factor:Double)->Double {
        let info=standInfo
        return max(Double(info.minimumMM),Double(info.shadowMM)*factor)
    }

    func write(threeMF: Bool,colors:[UInt8] = []) throws -> URL {
        let type=threeMF ? "3mf":"stl"
        let millimetres=settings.totalHeight.formatted(.number.locale(Locale(identifier:"en_US_POSIX")).grouping(.never).precision(.fractionLength(0...2)))
        let diameter=Double(data.baseWidthMM).formatted(.number.locale(Locale(identifier:"en_US_POSIX")).grouping(.never).precision(.fractionLength(0...2)))
        let suffix=settings.stand ? "-Sockel-"+diameter+"x"+String(settings.thickness):""
        let url=try exportURL(type).deletingLastPathComponent()
            .appendingPathComponent("RaumScan\(suffix)-\(millimetres)mm.\(type)")
        let written: Int32
        if threeMF,let materials {
            let n = materials.original.count
            guard colors.count==n*3 else { throw PrintFailure.export }
            written = rsWrite3MFRGB(data,url.path,colors,Int32(n))
        } else {
            written = threeMF ? rsWrite3MF(data,url.path) : rsWriteSTL(data,url.path)
        }
        guard written == 1 else { throw PrintFailure.export }
        return url
    }
}

/// Keep the measured object and its contact patch stationary. Only the
/// last strip joining the patch to the circular edge changes while dragging.
private final class StandStrip {
    let node=SCNNode()
    private let template:[SCNVector3]
    private let normals:SCNGeometrySource
    private let faces:SCNGeometryElement
    private let material=SCNMaterial()
    private let movable:Int
    private let originalDiameter:Float
    private let top:Float
    private var last=SIMD2<Float>(repeating:-1)

    init(_ object:PrintObject,colors:[Color]) {
        let data=object.data,mesh=data.surface,info=object.standInfo
        let first=Int(info.rimStart)
        let source=mesh.vertices!,indices=mesh.indices!
        let ring=Int(mesh.vertexCount)-first
        originalDiameter=data.baseWidthMM
        top=source[first+1].y
        movable=ring
        var position=[SCNVector3](),normal=[SCNVector3]()
        var triangles=[UInt32](),fixed=[UInt32:UInt32]()
        // The first vertex is the centre of the bottom face. Pairs of
        // upper/lower edge vertices follow in angular order.
        for i in first..<Int(mesh.vertexCount) {
            let v=source[i]
            position.append(SCNVector3(v.x,v.y,v.z))
            normal.append(SCNVector3(v.nx,v.ny,v.nz))
        }
        for i in Int(info.fixedIndexCount)..<Int(mesh.indexCount) {
            let index=indices[i]
            if Int(index)>=first {
                triangles.append(index-UInt32(first))
            } else if let local=fixed[index] {
                triangles.append(local)
            } else {
                let v=source[Int(index)],local=UInt32(position.count)
                fixed[index]=local
                triangles.append(local)
                position.append(SCNVector3(v.x,v.y,v.z))
                normal.append(SCNVector3(v.nx,v.ny,v.nz))
            }
        }
        template=position
        normals=SCNGeometrySource(normals:normal)
        faces=SCNGeometryElement(indices:triangles,primitiveType:.triangles)
        let base=object.materials?.base ?? -1
        material.diffuse.contents=colors.indices.contains(base) ? UIColor(colors[base]):UIColor(red:0.23,green:0.33,blue:0.49,alpha:1)
        material.lightingModel = .lambert
    }

    func resize(diameter:Float,thickness:Float) {
        let size=SIMD2<Float>(diameter,thickness)
        guard size != last else {return}
        last=size
        let k=diameter/originalDiameter
        var positions=template
        for i in 0..<movable {
            positions[i].x *= k
            positions[i].z *= k
            if i%2==0 {positions[i].y=top-thickness*0.001}
        }
        let shape=SCNGeometry(sources:[SCNGeometrySource(vertices:positions),normals],elements:[faces])
        shape.materials=[material]
        SCNTransaction.begin()
        SCNTransaction.disableActions=true
        node.geometry=shape
        SCNTransaction.commit()
    }
}

/// Reframe once for the real viewport. Compute the supporting frustum
/// directly on the finished body, including every point of the round rim.
private final class PrintScene: SCNView {
    var model:PrintObject?
    var strip:StandStrip?
    var previous=CGSize.zero
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width>5,bounds.height>5,previous != bounds.size,
              let mesh=model?.data.surface,let vertices=mesh.vertices,
              let node=pointOfView,let camera=node.camera else {return}
        previous=bounds.size
        camera.projectionDirection = .vertical
        camera.fieldOfView=43
        let back=simd_normalize(V(0.20,0.28,1))
        let right=simd_normalize(simd_cross(V(0,1,0),back))
        let up=simd_cross(back,right)
        let ty=tan(Float.pi*43/360)*0.90
        let tx=ty*Float(bounds.width/bounds.height)
        var support=SIMD4<Float>(repeating:-.infinity)
        var nearest = -Float.infinity
        let stand=model?.standInfo
        let first=Int(stand?.rimStart ?? 0)
        let expansion=2.5*(stand?.shadowMM ?? 0)/max(0.001,model?.data.baseWidthMM ?? 0)
        let underside=Float((model?.settings.thickness ?? 5)-30)*0.001
        for i in 0..<Int(mesh.vertexCount) {
            let v=vertices[i]
            var p=V(v.x,v.y,v.z)
            if strip != nil && i>=first {
                // Frame the entire slider range once, without changing
                // the user's camera or zoom each time a value moves.
                p.x *= expansion
                p.z *= expansion
                if (i-first)%2==0 {p.y=underside}
            }
            let x=simd_dot(right,p)/tx,y=simd_dot(up,p)/ty,z=simd_dot(back,p)
            support=simd_max(support,SIMD4<Float>(z+x,z-x,z+y,z-y))
            nearest=max(nearest,z)
        }
        let d=max((support.x+support.y)*0.5,(support.z+support.w)*0.5,nearest+0.001)
        let x=(support.x-support.y)*0.5*tx,y=(support.z-support.w)*0.5*ty
        let eye=right*x+up*y+back*d
        let center=V(0,(model?.data.heightMM ?? 0)*0.0005,0)
        node.simdTransform=simd_float4x4(columns:(SIMD4<Float>(right,0),SIMD4<Float>(up,0),
                                                 SIMD4<Float>(back,0),SIMD4<Float>(eye,1)))
        defaultCameraController.target=SCNVector3(center.x,center.y,center.z)
    }
}

struct PrintPreview: UIViewRepresentable {
    let object: PrintObject
    let colors: [Color]
    var tuning:PrintSettings?=nil
    func makeUIView(context: Context) -> SCNView {
        let view = PrintScene()
        view.model=object
        view.backgroundColor = .black
        let scene = SCNScene()
        view.scene = scene
        var result=object.data
        var pigments=object.materials
        if let plan=tuning,object.standInfo.fixedIndexCount>0 {
            let strip=StandStrip(object,colors:colors)
            view.strip=strip
            strip.resize(diameter:Float(object.diameter(for:plan.factor)),thickness:Float(plan.thickness))
            scene.rootNode.addChildNode(strip.node)
            // Exclude the movable strip from the static index buffers.
            result.surface.indexCount=object.standInfo.fixedIndexCount
            pigments=PrintMaterials(result)
        }
        let shape = pigments?.geometry(result.surface) ?? ScanModel.geometry(result.surface)
        let body = SCNNode(geometry:shape)
        body.name = "print"
        scene.rootNode.addChildNode(body)
        view.antialiasingMode = .multisampling4X
        illuminate(scene)
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.zNear = 0.0001
        camera.camera?.zFar = 150
        scene.rootNode.addChildNode(camera)
        view.pointOfView = camera
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.setNeedsLayout()
        return view
    }
    func updateUIView(_ uiView: SCNView,context: Context) {
        if let plan=tuning,let strip=(uiView as? PrintScene)?.strip {
            strip.resize(diameter:Float(object.diameter(for:plan.factor)),thickness:Float(plan.thickness))
        }
        guard !colors.isEmpty,
              let materials=uiView.scene?.rootNode.childNode(withName:"print",recursively:false)?.geometry?.materials,
              materials.count==colors.count else {return}
        for (i,color) in colors.enumerated() {materials[i].diffuse.contents = UIColor(color)}
    }
}

/// One presentation captures the scan and settings atomically. Reuse an
/// existing print when available, otherwise compute the contact patch once.
struct StandDraft: Identifiable {
    let id=UUID()
    var plan:PrintSettings
    let points:[Point]
    let spacing:Float
    var source:PrintObject?=nil
    var colors:[Color]=[]
}

struct StandEditor:View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scanPalette) private var palette
    @State private var plan:PrintSettings
    @State private var bodyMesh:PrintObject?
    @State private var issue:String?
    @State private var frame=0
    let input:StandDraft
    let apply:(PrintSettings)->Void

    init(input:StandDraft,apply:@escaping(PrintSettings)->Void) {
        self.input=input
        self.apply=apply
        var draft=input.plan
        draft.stand=true
        _plan=State(initialValue:draft)
    }

    private func prepare() async {
        guard bodyMesh==nil else {return}
        let settings=plan,points=input.points,pitch=input.spacing
        do {
            let model:PrintObject
            if let source=input.source,source.settings.stand,
               source.settings.height==settings.height,source.settings.detail==settings.detail,
               source.settings.bridge==settings.bridge,source.settings.colors==settings.colors {
                model=source
            } else {
                model=try await Task.detached(priority:.userInitiated) {
                    try PrintObject(points:points,spacing:pitch,settings:settings)
                }.value
            }
            guard !Task.isCancelled else {return}
            guard model.standInfo.shadowMM>0,model.standInfo.rimStart>0 else {throw PrintFailure.empty}
            plan.factor=max(plan.factor,model.minimumFactor)
            bodyMesh=model
        } catch {if !Task.isCancelled {issue=error.localizedDescription}}
    }

    private func number(_ x:Double)->String {
        x.formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
    }
    private func close(_ active:Bool) {
        var result=plan
        result.stand=active
        apply(result)
        dismiss()
    }
    private func track(_ title:String,_ value:String,_ binding:Binding<Double>,_ range:ClosedRange<Double>,
                       step:Double,id:String)->some View {
        VStack(spacing:0) {
            HStack {
                Text(title)
                Spacer()
                Text(value).monospacedDigit().foregroundStyle(palette.ink)
                    .accessibilityIdentifier("stand."+id+".value")
            }.font(.subheadline.weight(.medium))
            Slider(value:binding,in:range,step:step)
                .frame(minHeight:40).tint(palette.ink)
                .accessibilityLabel(title).accessibilityValue(Text(value))
                .accessibilityIdentifier("stand."+id)
        }
    }

    private func controls(_ model:PrintObject)->some View {
        let diameter=number(model.diameter(for:plan.factor))
        let factor=number(plan.factor)+" ×"
        let thickness=number(plan.thickness)+" mm"
        return VStack(spacing:9) {
            HStack(spacing:6) {
                HStack(spacing:6) {
                    Text("Ø \(diameter) mm").foregroundStyle(palette.ink)
                    Text("· \(number(plan.totalHeight)) mm gesamt").foregroundStyle(.secondary)
                }.accessibilityElement(children:.combine).accessibilityIdentifier("stand.summary")
                Spacer(minLength:0)
                Button {
                    plan.factor=max(model.minimumFactor,1.5)
                    plan.thickness=5
                } label:{Image(systemName:"arrow.counterclockwise").frame(width:44,height:44)}
                .accessibilityLabel("Standardwerte").accessibilityIdentifier("stand.reset")
            }.font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75).monospacedDigit()
            track("Konturfaktor",factor,$plan.factor,model.minimumFactor...2.5,step:0.05,id:"factor")
            track("Dicke",thickness,$plan.thickness,1...30,step:0.5,id:"thickness")
            HStack(spacing:10) {
                Button {close(false)} label:{
                    Text("Ohne Sockel").frame(maxWidth:.infinity,minHeight:31)
                }.buttonStyle(.bordered).foregroundStyle(.white).accessibilityIdentifier("stand.remove")
                Button {close(true)} label:{
                    Text("Übernehmen").frame(maxWidth:.infinity,minHeight:31)
                }.primaryControl().accessibilityIdentifier("stand.apply")
            }.controlSize(.large).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
        }.padding(.horizontal,18).padding(.bottom,10).background(Color.white.opacity(0.055))
    }
    var body:some View {
        VStack(spacing:0) {
            HStack {
                Button {dismiss()} label:{Image(systemName:"xmark").frame(width:44,height:44)}
                    .accessibilityLabel("Abbrechen").accessibilityIdentifier("stand.cancel")
                Spacer()
                Text("Runder Sockel").font(.headline)
                Spacer()
                Button {frame+=1} label:{Image(systemName:"viewfinder").frame(width:44,height:44)}
                    .accessibilityLabel("Einpassen")
            }.padding(.horizontal,12)
            if let model=bodyMesh {
                let original=model.materials?.original ?? []
                let ink=input.colors.count==original.count ? input.colors:original
                PrintPreview(object:model,colors:ink,tuning:plan)
                    .id(frame).frame(maxWidth:.infinity,maxHeight:.infinity)
                    .accessibilityLabel("3D-Vorschau mit verstellbarem Sockel")
                controls(model)
            } else if let issue {
                Spacer()
                Text(issue).multilineTextAlignment(.center).padding(24)
                Spacer()
            } else {
                Spacer()
                ProgressView().tint(.white).accessibilityLabel("Standfläche berechnen")
                Spacer()
            }
        }
        .background(Color.black.ignoresSafeArea()).preferredColorScheme(.dark)
        .task {await prepare()}
    }
}

struct PrintStudio: View {
    let job:PrintJob
    let voxel:Float
    var onBuilt: ((PrintRecord) throws -> Void)?
    @State private var settings:PrintSettings
    @State private var object:PrintObject?
    @State private var colors=[Color]()
    @State private var busy=false
    @State private var note:String?
    @State private var share:SharedFile?
    @State private var showingOptions=false
    @State private var standDraft:StandDraft?
    @State private var showingColors=false
    @State private var showingSection=false
    @State private var pending:PrintSettings?
    @State private var started=false
    @State private var work:Task<Void,Never>?
    @State private var reframe=0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scanPalette) private var palette

    init(job:PrintJob,voxel:Float,onBuilt:((PrintRecord) throws -> Void)?=nil) {
        self.job=job
        self.voxel=voxel
        self.onBuilt=onBuilt
        _settings=State(initialValue:job.settings)
    }

    private func remember(_ result:PrintObject) {
        guard let onBuilt else {return}
        let bytes=PrintMaterials.rgb(colors)
        let record=PrintRecord(crop:job.crop,settings:result.settings,diameter:result.data.baseWidthMM,
                               triangles:Int(result.data.surface.indexCount)/3,palette:bytes.isEmpty ? nil:bytes)
        do {try onBuilt(record)}
        catch {note="Verlauf konnte nicht gespeichert werden. "+error.localizedDescription}
    }

    private func calculate(_ plan:PrintSettings) {
        guard plan.valid,!busy else {return}
        busy=true
        note=nil
        let input=job.points,spacing=voxel,previous=object
        let stored=previous?.settings.colors==plan.colors ? PrintMaterials.rgb(colors):
            (job.settings.colors==plan.colors ? job.palette:nil)
        work=Task { @MainActor in
            defer {busy=false;work=nil}
            do {
                let body=try await Task.detached(priority:.userInitiated) {
                    try PrintObject(points:input,spacing:spacing,settings:plan)
                }.value
                guard !Task.isCancelled else {return}
                var paints=body.materials?.original ?? []
                if let stored,stored.count==paints.count*3 {
                    paints=paints.indices.map { index in
                        let i=3*index
                        return Color(.sRGB,red:Double(stored[i])/255,green:Double(stored[i+1])/255,blue:Double(stored[i+2])/255)
                    }
                }
                settings=plan
                colors=paints
                object=body
                remember(body)
                #if targetEnvironment(simulator) && DEBUG
                if Fixture.mode=="colorPrint" || Fixture.mode=="print" {
                    try await checkFiles(body)
                } else if Fixture.mode=="printSection" {showingSection=true}
                #endif
            } catch {
                guard !Task.isCancelled else {return}
                note=error.localizedDescription
                #if targetEnvironment(simulator) && DEBUG
                if Fixture.mode=="colorPrint" || Fixture.mode=="print" {Fixture.report(String(describing:error),error:true)}
                #endif
            }
        }
    }

    #if targetEnvironment(simulator) && DEBUG
    @MainActor private func checkFiles(_ body:PrintObject) async throws {
        let bytes=PrintMaterials.rgb(colors)
        let base=body.settings.stand
        guard bytes.count==12,abs(body.data.heightMM-(base ? 115:110))<0.01,
              base ? (100...104).contains(body.data.baseWidthMM):body.data.baseWidthMM==0 else {throw PrintFailure.export}
        let dir=Project.root.appendingPathComponent("export")
        let name=base ? "Orbit-Rund":"Orbit-Ohne"
        try await Task.detached {
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            for threeMF in [true,false] {
                let url=try body.write(threeMF:threeMF,colors:bytes)
                let file=dir.appendingPathComponent(name).appendingPathExtension(url.pathExtension)
                if FileManager.default.fileExists(atPath:file.path) {try FileManager.default.removeItem(at:file)}
                try FileManager.default.moveItem(at:url,to:file)
            }
        }.value
        Fixture.report("One solid · \(body.data.surface.indexCount/3) facets · Ø \(body.data.baseWidthMM) mm · \(body.data.heightMM) mm · 3MF and STL · \(bytes)")
    }
    #endif

    private func export(_ result:PrintObject,threeMF:Bool) {
        guard !busy else {return}
        busy=true
        note=nil
        remember(result)
        let bytes=PrintMaterials.rgb(colors)
        work=Task { @MainActor in
            defer {busy=false;work=nil}
            do {
                let url=try await Task.detached(priority:.userInitiated) {
                    try result.write(threeMF:threeMF,colors:bytes)
                }.value
                guard !Task.isCancelled else {return}
                share=SharedFile(url:url)
            } catch {if !Task.isCancelled {note=error.localizedDescription}}
        }
    }

    private func size(_ value:Float)->String {
        Double(value).formatted(.number.precision(.fractionLength(0...1)))
    }
    @ViewBuilder private func output(_ result:PrintObject)->some View {
        let data=result.data
        VStack(spacing:4) {
            HStack(spacing:8) {
                Button {showingSection=true} label:{
                    HStack(spacing:6) {
                        Image(systemName:"checkmark.seal.fill").foregroundStyle(palette.ink)
                        Text("Geschlossen · \(size(data.heightMM)) mm")
                    }.frame(minHeight:44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityHint("Querschnitt ansehen")
                    .accessibilityIdentifier("print.solid")
                Button {
                    standDraft=StandDraft(plan:settings,points:job.points,spacing:voxel,source:result,colors:colors)
                } label:{
                    HStack(spacing:5) {
                        Image(systemName:"slider.horizontal.3")
                        if result.settings.stand {
                            Text("Ø \(size(data.baseWidthMM)) × \(size(Float(result.settings.thickness))) mm")
                        } else {Text("Sockel")}
                    }.padding(.horizontal,10).frame(minHeight:44)
                        .background(palette.fill.opacity(0.52),in:Capsule())
                }.foregroundStyle(palette.ink).accessibilityHint("Sockel live anpassen")
                    .accessibilityIdentifier("print.adjust")
            }.font(.subheadline.monospacedDigit().weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
            if data.retainedFraction<0.99 {
                Text("\(Int((100*data.retainedFraction).rounded())) % der Messpunkte im Hauptmotiv. Auf fehlende Teile prüfen.")
                    .foregroundStyle(.orange).font(.footnote).multilineTextAlignment(.center)
            }
            HStack(spacing:10) {
                Button {export(result,threeMF:true)} label:{
                    Label("3MF",systemImage:"square.and.arrow.up").frame(maxWidth:.infinity,minHeight:31)
                }.primaryControl().accessibilityIdentifier("print.3mf")
                Button {export(result,threeMF:false)} label:{
                    Label("STL",systemImage:"square.and.arrow.up").frame(maxWidth:.infinity,minHeight:31)
                }.buttonStyle(.bordered).foregroundStyle(.white).accessibilityIdentifier("print.stl")
                if !colors.isEmpty {
                    Button {showingColors=true} label:{
                        HStack(spacing:-6) {
                            ForEach(colors.indices.prefix(4),id:\.self) { i in
                                Circle().fill(colors[i]).overlay(Circle().stroke(.black,lineWidth:1)).frame(width:17,height:17)
                            }
                        }.frame(minWidth:55,minHeight:48).padding(.horizontal,7)
                            .background(.white.opacity(0.11),in:RoundedRectangle(cornerRadius:15))
                    }.buttonStyle(.plain).accessibilityLabel("3MF-Farben").accessibilityIdentifier("print.colors")
                }
            }.controlSize(.large).font(.headline)
        }.padding(.horizontal,16).padding(.bottom,10).disabled(busy)
    }

    private var header:some View {
        HStack {
            Button("Fertig") {
                work?.cancel()
                if let object {remember(object)}
                dismiss()
            }.buttonStyle(.bordered).buttonBorderShape(.capsule).frame(minHeight:44)
                .accessibilityIdentifier("print.done")
            Spacer()
            if object != nil {
                Button {reframe+=1} label:{Image(systemName:"viewfinder").frame(width:44,height:44)}
                    .accessibilityLabel("Einpassen")
            }
            Button {showingOptions=true} label:{
                Image(systemName:"gearshape").frame(width:44,height:44).background(.white.opacity(0.10),in:Circle())
            }.accessibilityLabel("Druckoptionen").accessibilityIdentifier("print.options").disabled(busy)
        }.overlay {Text("Druckmodell").font(.headline).allowsHitTesting(false)}.padding(.horizontal,16)
    }
    var body:some View {
        VStack(spacing:0) {
            header
            ZStack {
                if let object {
                    PrintPreview(object:object,colors:colors).id("\(object.id)-\(reframe)")
                        .accessibilityLabel("Geschlossene 3D-Druckvorschau")
                }
                if busy {
                    ProgressView().tint(.white).padding(20).background(.regularMaterial,in:Circle())
                        .accessibilityLabel("Druckmodell wird verarbeitet")
                }
                if object==nil && !busy {
                    Button("Optionen anpassen"){showingOptions=true}.buttonStyle(.bordered)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            if let note {
                Text(note).font(.callout).multilineTextAlignment(.center)
                    .padding().background(.regularMaterial,in:RoundedRectangle(cornerRadius:18)).padding()
            }
            if let object {output(object)}
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear {if !started {started=true;calculate(settings)}}
        .fullScreenCover(item:$standDraft) { draft in
            StandEditor(input:draft) { plan in
                if plan != settings {calculate(plan)}
            }
        }
        .sheet(isPresented:$showingOptions,onDismiss:{
            if let plan=pending {pending=nil;calculate(plan)}
        }) {
            CalculationOptions(quality:.standard,photos:false,hasPhotos:false,
                               originalHeight:PrintJob.height(job.points),current:settings,points:job.points,
                               spacing:voxel,existing:object,swatches:colors,printingOnly:true) { _,_,plan,_ in
                pending=plan
            }
        }
        .sheet(isPresented:$showingSection) {
            if let object {PrintSectionView(model:object)}
        }
        .sheet(isPresented:$showingColors,onDismiss:{if let object {remember(object)}}) {
            if let object,let map=object.materials {
                NavigationStack {
                    Form {
                        Section {SpoolPicker(map:map,colors:$colors)}
                        Section {
                            let data=object.data
                            Text("\(size(data.widthMM)) × \(size(data.depthMM)) × \(size(data.heightMM)) mm")
                            Text("\(size(data.volumeCM3)) cm³ · \(Int(data.surface.indexCount)/3) Dreiecke")
                        }
                    }
                    .navigationTitle("3MF-Farben").navigationBarTitleDisplayMode(.inline)
                    .toolbar {ToolbarItem(placement:.confirmationAction){Button("Fertig"){showingColors=false}}}
                }.presentationDetents([.medium,.large])
            }
        }
        .sheet(item:$share) {Share(url:$0.url)}
    }
}
