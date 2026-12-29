import SwiftUI
import ARKit

struct Library: View {
    @EnvironmentObject var storage: Storage
    @Environment(\.dismiss) var dismiss
    @State private var settings = false
    @State private var pending: Project?
    @State private var search = ""
    @State private var projects = [Project]()
    @State private var error: String?
    func refresh() {
        do { projects = try Project.list() } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Image(systemName: "cube.transparent.fill").font(.largeTitle).foregroundStyle(.mint)
                        VStack(alignment: .leading) {
                            Text("\(projects.count) Projekte").font(.headline)
                            Text("\(projects.reduce(0) { $0 + $1.count }.formatted()) Punkte").font(.caption.monospacedDigit())
                        }
                        Spacer()
                        Button { settings = true } label: {
                            Label(storage.automatic ? "Auto" : "Dateien", systemImage: "icloud")
                        }.buttonStyle(.bordered)
                    }
                    if !storage.status.isEmpty { Text(storage.status).font(.footnote) }
                }.listRowBackground(LinearGradient(colors: [.teal.opacity(0.27),.indigo.opacity(0.2)],startPoint:.leading,endPoint:.trailing))
                if let error { Text(error).foregroundStyle(.orange) }
                if projects.isEmpty {
                    ContentUnavailableView("Erster Scan", systemImage: "viewfinder.circle",
                        description: Text("Objekt anvisieren und langsam umrunden. Die erste stabile Kameraposition wird zum Ursprung."))
                }
                ForEach(projects.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { project in
                    NavigationLink { Editor(project: project).environmentObject(storage) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(project.name).font(.headline)
                            Text(project.date.formatted()).font(.caption).foregroundStyle(.secondary)
                            HStack {
                                Label(project.count.formatted(), systemImage: "cube.transparent")
                                if project.location != nil { Image(systemName: "location.fill") }
                                Text(project.radius == nil ? "Raum" : "Objekt")
                            }.font(.caption.monospacedDigit()).foregroundStyle(.mint)
                        }.padding(.vertical, 6)
                    }.contextMenu {
                        Button("Kopie sichern", systemImage: "icloud.and.arrow.up") {
                            if storage.destination.isEmpty { settings = true } else { storage.backup(project) }
                        }
                        Button("Auslagern", systemImage: "externaldrive") {
                            if storage.destination.isEmpty { settings = true } else { pending = project }
                        }
                    }
                }
            }
            .disabled(storage.working)
            .navigationTitle("RaumScan")
            .searchable(text: $search, prompt: "Projekt suchen")
            .toolbar {
                Button("Sicherungen", systemImage: "icloud") { settings = true }
            }
            .sheet(isPresented: $settings) { BackupSettings(storage: storage) }
            .onChange(of: storage.generation) { refresh() }
            .confirmationDialog("Projekt auslagern?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { project in
                Button("Sichern und lokal entfernen", role: .destructive) { storage.backup(project, offload: true) }
            } message: { project in
                Text("„\(project.name)“ wird im Ordner „\(storage.destination)“ gesichert und nach dem Datenabgleich lokal entfernt. Für iCloud Drive muss der Upload bestätigt sein. Bei anderen Diensten prüft die App nur die Datei vor Ort.")
            }
            .onAppear { refresh(); storage.checkUploads() }
            .safeAreaInset(edge: .bottom) {
                Button { dismiss() } label: {
                    Label("Zur Kamera", systemImage: "plus.viewfinder").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large).padding()
            }

        }
    }
}

struct Live: UIViewRepresentable {
    let scanner: Scanner
    func makeUIView(context: Context) -> SCNView { scanner.view }
    func updateUIView(_ uiView: SCNView, context: Context) {}
}

struct ScannerHome: View {
    @StateObject private var storage = Storage()
    @State private var cycle = UUID()
    @State private var library = false
    @State private var saved: Project?
    @State private var recovered = false
    @State private var recoveryError = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if recovered && !library && saved == nil {
                Capture(openLibrary: { library = true }, reset: { cycle = UUID() }) { project in
                    if storage.automatic { storage.backup(project) }
                    saved = project
                }.id(cycle)
            } else { ProgressView() }
        }
        .task {
            guard !recovered else { return }
            do { try await Task.detached(priority: .userInitiated) { try Draft.recover() }.value }
            catch { recoveryError = true }
            recovered = true
        }
        .alert("Ein unterbrochener Scan konnte nicht geladen werden.", isPresented: $recoveryError) { Button("OK") {} }
        .fullScreenCover(isPresented: $library) {
            Library().environmentObject(storage)
        }
        .fullScreenCover(item: $saved) { project in
            NavigationStack {
                Editor(project: project)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { Button("Fertig") { saved = nil } }
                    }
            }.environmentObject(storage)
        }
    }
}

struct Capture: View {
    let openLibrary: () -> Void
    let reset: () -> Void
    let completed: (Project) -> Void
    @StateObject private var scanner = Scanner()
    @AppStorage("objectRadius") private var radius = 1.0
    @AppStorage("roomMode") private var room = false
    @State private var options = false
    @State private var discard = false
    @AppStorage("directLiDAR") private var direct = false
    @AppStorage("forceGray") private var forceGray = false
    @AppStorage("scanSpacing") private var spacing = 0.01
    @AppStorage("subjectVision") private var useVision = true
    @AppStorage("frequency") private var frequency = 2
    @AppStorage("lampLevel") private var level = 0.5
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Live(scanner: scanner).ignoresSafeArea()
            if scanner.grayscale && !scanner.pointsOnly, let image = scanner.depthImage {
                GeometryReader { geo in
                    Image(uiImage:image).resizable().scaledToFill()
                        .frame(width:geo.size.width,height:geo.size.height).clipped()
                }.ignoresSafeArea().allowsHitTesting(false)
            }
            ViewfinderShade()
            ScanControls(active: scanner.active, paused: scanner.paused, pointsOnly: scanner.pointsOnly,
                         room: room, ready: scanner.active || scanner.ready,
                         title: scanner.name ?? "RaumScan",
                         status: scanner.hint,
                         distance: scanner.active ? "\(scanner.count.formatted()) Punkte" : scanner.distance,
                         info: scanner.active ? scanner.performance : (scanner.grayscale ? "LiDAR S/W · 5 m" : "LiDAR · 5 m"),
                         primary: shutter, left: {
                if scanner.active { scanner.togglePause() } else { openLibrary() }
            }, right: {
                if scanner.active { scanner.togglePoints() } else { options = true }
            }, select: { room = $0 })
            VStack {
                LightBar(scanner:scanner,lamp:scanner.lamp,level:level) {
                    direct = !scanner.direct
                    reset()
                }
                Spacer()
            }.padding(.top,49).padding(.horizontal,18)
            if scanner.busy { ProgressView().padding(20).background(.regularMaterial, in: Circle()) }
        }
        .disabled(scanner.busy)
        .onAppear { scanner.prepare() }
        .onDisappear { scanner.close() }
        .onChange(of:phase) { _, state in
            if state == .background { scanner.lamp.stop() }
            if state == .active && scanner.permissionDenied { reset() }
        }
        .onChange(of:forceGray) { _, value in scanner.setGray(value) }
        .sheet(isPresented: $options) {
            NavigationStack {
                Form {
                    Section {
                        Picker("Objektradius", selection: $radius) {
                            Text("0,5 m").tag(0.5)
                            Text("1 m").tag(1.0)
                            Text("2 m").tag(2.0)
                        }.pickerStyle(.segmented)
                    } header: { Text("Objekt") } footer: {
                        Text("Der Radius beginnt am anvisierten Punkt. Wähle genug Platz für die Rückseite. Im Raummodus gilt nur die Reichweite von 5 m.")
                    }
                    Section("Licht und Aufnahme") {
                        Picker("Lichtstärke",selection:$level) {
                            Text("20 %").tag(0.2)
                            Text("50 %").tag(0.5)
                            Text("100 %").tag(1.0)
                        }.pickerStyle(.segmented)
                        Toggle("Immer S/W-Tiefenbild",isOn:$forceGray).disabled(scanner.direct)
                        Toggle("Objekt mit Vision freistellen",isOn:$useVision).disabled(room || scanner.direct)
                        Picker("Punktabstand",selection:$spacing) {
                            Text("5 mm").tag(0.005)
                            Text("10 mm").tag(0.01)
                            Text("20 mm").tag(0.02)
                        }.pickerStyle(.segmented)
                        Text("Im Dunkeln zeigt Auto die Tiefe in Graustufen. „LiDAR S/W“ nutzt den Tiefensensor direkt. Langsam an Kanten entlang bewegen. Eine einzelne glatte Fläche gibt zu wenig Halt.").font(.footnote)
                    }
                    Section {
                        Picker("Bilder pro Sekunde",selection:$frequency) {
                            Text("Aus").tag(0)
                            Text("1 / s").tag(1)
                            Text("2 / s").tag(2)
                            Text("4 / s").tag(4)
                        }.pickerStyle(.segmented)
                    } header: { Text("Einzelbilder und Tiefendaten") } footer: {
                        Text("Maximale Bildrate für die spätere Neuberechnung. Auto sichert unbeschnittene Kamerabilder als JPEG, der direkte LiDAR-Modus speichert S/W-Tiefenbilder als PNG. Bilder können auch Personen und Hintergründe außerhalb des Zuschnitts zeigen.")
                    }
                    Section("Sensoren") {
                        LabeledContent("Standort", value: scanner.accuracy.map { "± \(Int($0)) m" } ?? "Nicht verfügbar")
                        LabeledContent("Ursprung", value: "Kamera bei Scanstart")
                    }
                }.navigationTitle("Optionen")
                .toolbar { Button("Fertig") { options = false } }
                .presentationDetents([.medium, .large])
            }
        }
        .confirmationDialog("Aufnahme ohne Punkte verwerfen?", isPresented: $discard) {
            Button("Verwerfen", role: .destructive) { scanner.discard(done: reset) }
        }
        .alert("RaumScan", isPresented: Binding(get: { scanner.error != nil }, set: { if !$0 { scanner.error = nil } })) {
            Button("OK") { scanner.error = nil }
        } message: { Text(scanner.error ?? "") }
    }

    private func shutter() {
        if !scanner.active {
            scanner.start(radius:room ? nil : Float(radius),spacing:Float(spacing),vision:useVision,frequency:frequency)
        } else if scanner.count == 0 {
            discard = true
        } else { scanner.save(done: completed) }
    }
}

struct Viewer: UIViewRepresentable {
    let points: [Point]
    let bounds: Bounds
    let model: ScanModel?
    @Binding var measurement: String
    func makeCoordinator() -> PickerDelegate { PickerDelegate(self) }
    final class PickerDelegate: NSObject {
        let owner: Viewer
        var first: V?
        var dots = [SCNNode]()
        init(_ viewer: Viewer) { owner = viewer }
        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? SCNView, let camera = view.pointOfView else { return }
            let pos = gesture.location(in: view)
            let near = view.unprojectPoint(SCNVector3(Float(pos.x),Float(pos.y),0))
            let start = V(near.x,near.y,near.z)
            let ray = simd_normalize(start - camera.presentation.simdWorldPosition)
            guard let p = closestPoint(owner.points, start: start, direction: ray,
                                       tolerance: 4 / Float(max(1,view.bounds.height))) else {
                owner.measurement = "Kein Treffer · näher heranzoomen"
                return
            }
            if first == nil {
                dots.forEach { $0.removeFromParentNode() }
                dots.removeAll()
            }
            let sphere = SCNSphere(radius: CGFloat(max(0.004,simd_distance(start,p)*0.009)))
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = UIColor.systemOrange
            sphere.materials = [material]
            let dot = SCNNode(geometry: sphere)
            dot.simdPosition = p
            view.scene?.rootNode.addChildNode(dot)
            dots.append(dot)
            if let a = first {
                owner.measurement = String(format: "Abstand ≈ %.2f m · erneut tippen", simd_distance(a,p))
                first = nil
            } else {
                first = p
                owner.measurement = "Zweiten Punkt antippen"
            }
        }
    }
    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.backgroundColor = UIColor(white: 0.06, alpha: 1)
        let scene = SCNScene()
        v.scene = scene
        if let model {
            scene.rootNode.addChildNode(SCNNode(geometry: model.sceneGeometry()))
            illuminate(scene)
        } else {
            scene.rootNode.addChildNode(SCNNode(geometry: geometry(points)))
        }
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.zNear = 0.005
        camera.camera?.zFar = 500
        let distance = max(0.2, simd_length(bounds.high - bounds.low)*1.6)
        camera.simdPosition = bounds.center + V(0,distance*0.25,distance)
        camera.simdLook(at: bounds.center)
        scene.rootNode.addChildNode(camera)
        v.pointOfView = camera
        v.allowsCameraControl = true
        v.defaultCameraController.target = SCNVector3(bounds.center.x,bounds.center.y,bounds.center.z)
        v.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(PickerDelegate.tap(_:))))
        return v
    }
    func updateUIView(_ uiView: SCNView, context: Context) {}
}

struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}
struct Share: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct Editor: View {
    @EnvironmentObject var storage: Storage
    @State var project: Project
    @State private var points = [Point]()
    @State private var visible = [Point]()
    @State private var revision = UUID()
    @State private var file: SharedFile?
    @State private var note = ""
    @State private var busy = false
    @State private var axis = 0
    @State private var surface: ScanModel?
    @State private var viewingMesh = false
    @State private var movieProgress: Double?
    @State private var printSheet = false
    @State private var operation: Task<Void,Never>?
    @State private var editingName = false
    @State private var newName = ""
    @State private var activity = ""
    @State private var measurement = "Zwei Punkte für den Abstand antippen"
    init(project: Project) { _project = State(initialValue: project) }
    func update() {
        surface = nil
        viewingMesh = false
        measurement = "Zwei Punkte für den Abstand antippen"
        visible = points.filter { project.crop.contains($0.p) }
        revision = UUID()
        note = ""
    }
    func export(_ format: String) {
        guard !busy && !visible.isEmpty else { return }
        busy = true
        note = ""
        let snapshot = project, data = visible, cached = surface
        let needsMesh = ["3D","USDZ","MP4"].contains(format)
        activity = needsMesh && cached == nil ? "Oberfläche wird berechnet" : "Export läuft"
        operation = Task { @MainActor in
            defer { busy = false; movieProgress = nil; operation = nil }
            do {
                if needsMesh {
                    let model: ScanModel
                    if let cached { model = cached }
                    else {
                        model = try await Task.detached(priority: .userInitiated) {
                            try ScanModel(data, voxel: snapshot.voxelSize ?? 0.01)
                        }.value
                        try Task.checkCancellation()
                        surface = model
                    }
                    if format == "3D" {
                        viewingMesh = true
                        revision = UUID()
                        return
                    }
                    let url: URL
                    if format == "USDZ" {
                        activity = "USDZ wird geschrieben"
                        url = try await Task.detached(priority:.userInitiated) { try model.usdz() }.value
                    } else {
                        activity = "360°-Video wird erstellt"
                        movieProgress = 0
                        url = try await Turntable.write(model:model) { value in
                            Task { @MainActor in if busy { movieProgress = value } }
                        }
                    }
                    try Task.checkCancellation()
                    file = SharedFile(url:url)
                } else {
                    let url = try await Task.detached(priority:.userInitiated) {
                        if format == "E57" { return try snapshot.e57(data) }
                        return try snapshot.export(data, ply: format == "PLY")
                    }.value
                    try Task.checkCancellation()
                    file = SharedFile(url:url)
                }
            } catch is CancellationError { note = "Export abgebrochen" }
            catch { note = error.localizedDescription }
        }
    }

    private var displayMode: some View {
        Picker("Ansicht",selection: Binding(get: { viewingMesh }, set: { mesh in
            if mesh { export("3D") }
            else { viewingMesh = false; revision = UUID() }
        })) {
            Text("Punktwolke").tag(false)
            Text("3D-Modell").tag(true)
        }.pickerStyle(.segmented)
    }

    private var exportMenu: some View {
        Menu {
            Button("3D-Druck · 3MF und STL",systemImage:"printer.fill") { printSheet = true }
            Section("3D-Modell") {
                Button("USDZ · Apple AR",systemImage:"arkit") { export("USDZ") }
                Button("MP4 · 360°-Video", systemImage:"video") { export("MP4") }
            }
            Section("Punktwolke") {
                Button("E57 · ReCap / Revit") { export("E57") }
                Button("PTS · ReCap / Revit") { export("PTS") }
                Button("PLY · RGB") { export("PLY") }
            }
        } label: {
            Label("Exportieren",systemImage:"square.and.arrow.up").frame(maxWidth:.infinity)
        }.buttonStyle(.borderedProminent).controlSize(.large).disabled(visible.isEmpty)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if !visible.isEmpty {
                    displayMode
                    Viewer(points: visible, bounds: project.crop, model: viewingMesh ? surface : nil, measurement: $measurement).id(revision)
                        .frame(height: 340).clipShape(RoundedRectangle(cornerRadius: 20))
                }
                if viewingMesh, let surface {
                    Text("\(surface.triangles.formatted()) Dreiecke · Raster \(Int((surface.pitch*1000).rounded())) mm")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Text(measurement).font(.footnote).foregroundStyle(.mint)
                Text("\(visible.count.formatted()) von \(project.count.formatted()) Punkten")
                    .font(.subheadline.monospacedDigit())
                exportMenu
                if let fix = project.location {
                    Text(String(format: "%.5f°, %.5f°  ± %.0f m",fix.latitude,fix.longitude,fix.accuracy))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if project.pressureKPa != nil || project.magneticHeadingDegrees != nil {
                    DisclosureGroup("Sensordaten") {
                        if let heading = project.magneticHeadingDegrees {
                            Text(String(format: "Magnetischer Kurs am Start %.0f° ± %.0f°",heading,project.headingAccuracyDegrees ?? 0))
                        }
                        if let h = project.relativeHeightChangeMeters, let pressure = project.pressureKPa {
                            Text(String(format: "Höhenänderung %.2f m · %.1f hPa",h,pressure*10))
                        }
                    }.font(.footnote)
                }
                if !points.isEmpty {
                    Picker("Zuschnitt", selection: $axis) {
                        Text("Breite").tag(0)
                        Text("Höhe").tag(1)
                        Text("Tiefe").tag(2)
                    }.pickerStyle(.segmented)
                    let lo = project.extent.low[axis], hi = project.extent.high[axis]
                    if lo < hi {
                        Text(String(format: "%.2f m … %.2f m", project.crop.low[axis], project.crop.high[axis]))
                        Slider(value: Binding(get: { project.crop.low[axis] },
                            set: { project.crop.low[axis] = min($0,project.crop.high[axis]) }),
                            in: lo...hi, onEditingChanged: { if !$0 { update() } })
                        Slider(value: Binding(get: { project.crop.high[axis] },
                            set: { project.crop.high[axis] = max($0,project.crop.low[axis]) }),
                            in: lo...hi, onEditingChanged: { if !$0 { update() } })
                    }
                    HStack {
                        Button("Zurücksetzen") { project.crop = project.extent; update() }
                        Button("Sichern") {
                            do { try project.save(); note = "Zuschnitt gesichert"; if storage.automatic { storage.backup(project) } }
                            catch { note = error.localizedDescription }
                        }.disabled(visible.isEmpty)
                    }.buttonStyle(.bordered)
                }
                Text("Für Revit zuerst E57 oder PTS in ReCap indexieren. Maßstab in Metern, Z nach oben.").font(.footnote).foregroundStyle(.secondary)

                Text(note).font(.footnote)
            }.padding()
        }.navigationTitle(project.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Umbenennen",systemImage:"pencil") {
                newName = project.name
                editingName = true
            }.disabled(busy || storage.working)
        }
        .alert("Projektname",isPresented:$editingName) {
            TextField("Name",text:$newName)
            Button("Abbrechen",role:.cancel) {}
            Button("Sichern") {
                let name = String(newName.trimmingCharacters(in:.whitespacesAndNewlines).prefix(80))
                guard !name.isEmpty else { return }
                var changed = project
                changed.name = name
                do {
                    try changed.save()
                    project = changed
                    if storage.automatic { storage.backup(project) }
                } catch { note = error.localizedDescription }
            }
        }
        .disabled(busy || storage.working)
        .overlay {
            if busy {
                VStack(spacing:16) {
                    if let movieProgress { ProgressView(value: movieProgress).frame(width:200) }
                    else { ProgressView() }
                    Text(activity).font(.subheadline)
                    Button("Abbrechen",role:.cancel) { operation?.cancel() }
                }.padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
            }
        }
        .onDisappear { operation?.cancel() }
        .task {
            do { points = try project.load(); update() } catch { note = error.localizedDescription }
        }
        .sheet(isPresented:$printSheet) {
            PrintStudio(points:visible,voxel:project.voxelSize ?? 0.01)
        }
        .sheet(item: $file) { Share(url: $0.url) }
    }
}
