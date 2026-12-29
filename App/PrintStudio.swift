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

struct PrintSettings: Equatable {
    var height: Double
    var base = 0
    var thickness = 5.0
    var width: Double
    var detail = 1
    var bridge = 1
    var plan: RSPrintPlan {
        RSPrintPlan(objectHeightMM:Float(height),baseHeightMM:Float(thickness),
                    baseWidthMM:Float(width),baseShape:Int32(base),detail:Int32(detail),bridge:Int32(bridge))
    }
    var valid: Bool {
        (5...5000).contains(height) && (base==0 || ((1...80).contains(thickness) && (2...5000).contains(width)))
    }
}

final class PrintObject: Identifiable {
    let id = UUID()
    let data: RSPrint
    let settings: PrintSettings

    init(points: [Point], spacing: Float, settings: PrintSettings) throws {
        self.settings = settings
        var xyz = [Float]()
        xyz.reserveCapacity(points.count*3)
        for value in points {
            xyz.append(value.p.x)
            xyz.append(value.p.y)
            xyz.append(value.p.z)
        }
        let result = rsPrintable(xyz,Int32(points.count),spacing,settings.plan)
        guard result.closed==1, result.surface.owner != nil else { throw PrintFailure.empty }
        self.data = result
    }
    deinit { rsFreePrint(data) }

    func write(threeMF: Bool) throws -> URL {
        let url = try exportURL(threeMF ? "3mf" : "stl")
        let written = threeMF ? rsWrite3MF(data,url.path) : rsWriteSTL(data,url.path)
        guard written == 1 else { throw PrintFailure.export }
        return url
    }
}

struct PrintPreview: UIViewRepresentable {
    let object: PrintObject
    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = UIColor(red:0.045,green:0.073,blue:0.099,alpha:1)
        let scene = SCNScene()
        view.scene = scene
        let result = object.data
        scene.rootNode.addChildNode(SCNNode(geometry:ScanModel.geometry(result.surface)))
        illuminate(scene)
        let center = V(0,result.heightMM*0.0005,0)
        let extent = V(result.widthMM,result.heightMM,result.depthMM)*0.001
        let radius = max(0.008,simd_length(extent)*1.12)
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.zNear = 0.0001
        camera.camera?.zFar = 150
        camera.camera?.fieldOfView = 52
        camera.simdPosition = center + V(0.36,0.28,1)*radius
        camera.simdLook(at:center)
        scene.rootNode.addChildNode(camera)
        view.pointOfView = camera
        view.allowsCameraControl = true
        view.defaultCameraController.target = SCNVector3(0,center.y,0)
        return view
    }
    func updateUIView(_ uiView: SCNView,context: Context) {}
}

struct PrintStudio: View {
    let points: [Point]
    let voxel: Float
    private let realHeight: Double
    @State private var settings: PrintSettings
    @State private var object: PrintObject?
    @State private var busy = false
    @State private var note: String?
    @State private var share: SharedFile?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var numberActive: Bool

    init(points: [Point],voxel: Float) {
        self.points = points
        self.voxel = voxel
        var bounds = Bounds()
        for p in points { bounds.add(p.p) }
        let size = points.isEmpty ? V.zero : bounds.high-bounds.low
        realHeight = Double(size.y)*1000
        let height = min(180.0,max(5.0,Double(size.y)*1000))
        let width = min(1000,max(10,Double(max(size.x,size.z))/max(Double(size.y),0.001)*height*1.03))
        _settings = State(initialValue:PrintSettings(height:height.rounded(),width:width.rounded()))
    }

    private func calculate() {
        guard settings.valid, !busy else { return }
        numberActive = false
        busy = true
        note = nil
        let plan = settings, input = points, spacing = voxel
        object = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                object = try await Task.detached(priority:.userInitiated) {
                    try PrintObject(points:input,spacing:spacing,settings:plan)
                }.value
                #if targetEnvironment(simulator) && DEBUG
                if Fixture.mode == "print", let object {
                    Fixture.report("Closed print body with \(object.data.surface.indexCount/3) triangles")
                }
                #endif
            } catch {
                note = error.localizedDescription
                #if targetEnvironment(simulator) && DEBUG
                if Fixture.mode == "print" { Fixture.report(String(describing:error),error:true) }
                #endif
            }
        }
    }
    private func export(_ result: PrintObject, threeMF: Bool) {
        guard !busy && result.settings == settings else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let url = try await Task.detached(priority:.userInitiated) { try result.write(threeMF:threeMF) }.value
                share = SharedFile(url:url)
            } catch { note = error.localizedDescription }
        }
    }

    private func dimension(_ title: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("mm",value:value,format:.number.precision(.fractionLength(0...2)))
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .monospacedDigit().frame(minWidth:68,maxWidth:112)
                .focused($numberActive)
            Text("mm").foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        Group {
            Section {
                dimension("Motivhöhe",$settings.height)
                if realHeight >= 5 && realHeight <= 5000 {
                    Button(String(format:"Originalhöhe übernehmen · %.1f mm",realHeight)) {
                        settings.width = min(5000,max(2,settings.width*realHeight/max(1,settings.height)))
                        settings.height = realHeight
                    }
                }
                Picker("Sockel",selection:$settings.base) {
                    Text("Ohne").tag(0)
                    Text("Rund").tag(1)
                    Text("Quadrat").tag(2)
                }.pickerStyle(.segmented)
                if settings.base != 0 {
                    dimension("Sockelhöhe",$settings.thickness)
                    dimension(settings.base==1 ? "Durchmesser ab" : "Breite ab",$settings.width)
                    Text("Der Sockel wird bei Bedarf bis unter die Standfläche verbreitert und mit dem Modell verbunden.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !settings.valid {
                    Text("Motivhöhe 5–5.000 mm, Sockelhöhe 1–80 mm, Breite 2–5.000 mm.")
                        .font(.footnote).foregroundStyle(.orange)
                }
            } header: { Text("Maße und Standfläche") }
            Section {
                Picker("Detailgrad",selection:$settings.detail) {
                    Text("Entwurf").tag(0)
                    Text("Standard").tag(1)
                    Text("Fein").tag(2)
                }
                Picker("Lücken schließen",selection:$settings.bridge) {
                    Text("Klein").tag(0)
                    Text("Normal").tag(1)
                    Text("Stark").tag(2)
                }
            } footer: {
                Text("Nur der größte zusammenhängende Körper bleibt. Der Lückenschluss kann feine Details und Öffnungen verändern. Schneide zuerst Boden und Umgebung ab.")
            }
        }
    }

    @ViewBuilder private func review(_ result: PrintObject) -> some View {
        Section {
            PrintPreview(object:result).id(result.id).frame(height:264).id("review")
                .listRowInsets(EdgeInsets())
            Label("Geschlossen · ein Körper",systemImage:"checkmark.seal.fill").foregroundStyle(.mint)
            let data = result.data
            Text(String(format:"%.1f × %.1f × %.1f mm",data.widthMM,data.depthMM,data.heightMM))
                .font(.headline.monospacedDigit())
            Text("Breite × Tiefe × Gesamthöhe").font(.caption).foregroundStyle(.secondary)
            Text(String(format:"%.1f cm³ · %d Dreiecke",data.volumeCM3,data.surface.indexCount/3)).font(.footnote)
            if data.retainedFraction < 0.99 {
                Text(String(format:"%.0f %% der Messpunkte gehören zum Hauptmotiv. Prüfe, ob Teile fehlen.",100*data.retainedFraction))
                    .foregroundStyle(.orange).font(.footnote)
            }
        } header: { Text("Druckvorschau") } footer: {
            Text("Volumen des geschlossenen Modells. Materialverbrauch, Überhänge und Stützen im Slicer prüfen.")
        }
    }
    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                Form {
                    if let object, object.settings == settings { review(object) }
                    if let note { Text(note).foregroundStyle(.orange).id("warning") }
                    controls
                }
                .onChange(of:object?.id) { if object != nil { withAnimation { reader.scrollTo("review",anchor:.top) } } }
                .onChange(of:note) { if note != nil { withAnimation { reader.scrollTo("warning",anchor:.top) } } }
            }
            #if targetEnvironment(simulator) && DEBUG
            .onAppear {
                if Fixture.mode == "print" {
                    settings.base = 1
                    settings.height = 110
                    calculate()
                }
            }
            #endif
            .disabled(busy)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("3D-Druck").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) { Button("Fertig") { dismiss() } }
                ToolbarItemGroup(placement:.keyboard) { Spacer(); Button("Fertig") { numberActive = false } }
            }
            .safeAreaInset(edge:.bottom) {
                HStack(spacing:12) {
                    if busy {
                        ProgressView("Druckmodell wird verarbeitet …").frame(maxWidth:.infinity)
                    } else if let object, object.settings == settings {
                        Button { export(object,threeMF:true) } label: {
                            Label("3MF",systemImage:"square.and.arrow.up").frame(maxWidth:.infinity)
                        }.buttonStyle(.borderedProminent)
                        Button { export(object,threeMF:false) } label: {
                            Label("STL",systemImage:"square.and.arrow.up").frame(maxWidth:.infinity)
                        }.buttonStyle(.bordered)
                    } else {
                        Button { calculate() } label: {
                            Label("Druckmodell berechnen",systemImage:"cube.fill").frame(maxWidth:.infinity)
                        }.buttonStyle(.borderedProminent).disabled(!settings.valid)
                    }
                }.controlSize(.large).padding().background(.bar)
            }
            .sheet(item:$share) { Share(url:$0.url) }
        }
    }
}
