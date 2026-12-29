import SwiftUI
import ARKit

@main
struct RaumScan: App {
    var body: some Scene {
        WindowGroup { Library().preferredColorScheme(.dark).tint(.mint) }
    }
}

struct Library: View {
    @StateObject private var storage = Storage()
    @State private var settings = false
    @State private var pending: Project?
    @State private var search = ""
    @State private var projects = [Project]()
    @State private var scanning = false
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
                Text("„\(project.name)“ wird im Ordner „\(storage.destination)“ gesichert und nach erfolgreichem Lesen lokal entfernt. Der iCloud-Upload kann noch ausstehen.")
            }
            .onAppear { refresh() }
            .safeAreaInset(edge: .bottom) {
                Button { scanning = true } label: {
                    Label("Neuer Scan", systemImage: "plus.viewfinder").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large).padding()
            }
            .fullScreenCover(isPresented: $scanning, onDismiss: refresh) { Capture().environmentObject(storage) }
        }
    }
}

struct Live: UIViewRepresentable {
    let scanner: Scanner
    func makeUIView(context: Context) -> ARSCNView { scanner.view }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

struct Capture: View {
    @EnvironmentObject var storage: Storage
    @Environment(\.dismiss) var dismiss
    @StateObject private var scanner = Scanner()
    @State private var radius: Float = 1
    @State private var name = "Scan " + Date.now.formatted()
    @State private var discard = false
    var body: some View {
        ZStack {
            Live(scanner: scanner).ignoresSafeArea()
            if !scanner.active { Image(systemName: "plus").font(.title).shadow(radius: 2) }
            VStack {
                HStack {
                    Button("Schließen") { if scanner.active { discard = true } else { dismiss() } }
                    Spacer()
                    Text(scanner.accuracy.map { "GPS ±\(Int($0)) m" } ?? "Ohne GPS")
                }.font(.subheadline)
                if !scanner.active { TextField("Projektname", text: $name).textFieldStyle(.roundedBorder) }
                Text(scanner.status).font(.headline)
            }.padding().background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
                .padding().frame(maxHeight: .infinity, alignment: .top)
            VStack(spacing: 12) {
                if let error = scanner.error { Text(error).foregroundStyle(.orange) }
                if scanner.active {
                    Text("\(scanner.count.formatted()) Punkte").font(.title2.monospacedDigit())
                    Button("Projekt sichern") { scanner.save(name: name) { p in if storage.automatic { storage.backup(p) }; dismiss() } }
                        .disabled(scanner.count == 0)
                } else {
                    Picker("Radius", selection: $radius) {
                        Text("0,5 m").tag(Float(0.5))
                        Text("1 m").tag(Float(1))
                        Text("2 m").tag(Float(2))
                        Text("Raum").tag(Float(0))
                    }.pickerStyle(.segmented)
                    Text(radius == 0 ? "Bis 5 m um die Kamera" : "Objektradius um das erste Ziel im Fadenkreuz")
                        .font(.footnote)
                    Button("Scan starten") { scanner.start(radius: radius == 0 ? nil : radius) }
                        .disabled(scanner.status != "Bereit" || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.buttonStyle(.borderedProminent).controlSize(.large).padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                .padding().frame(maxHeight: .infinity, alignment: .bottom)
        }
        .disabled(scanner.busy)
        .onAppear { scanner.prepare() }.onDisappear { scanner.close() }
        .confirmationDialog("Aufnahme verwerfen?", isPresented: $discard) {
            Button("Verwerfen", role: .destructive) { dismiss() }
        }
    }
}

struct Viewer: UIViewRepresentable {
    let points: [Point]
    let bounds: Bounds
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
        scene.rootNode.addChildNode(SCNNode(geometry: geometry(points)))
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
    @State private var measurement = "Zwei Punkte für den Abstand antippen"
    init(project: Project) { _project = State(initialValue: project) }
    func update() {
        measurement = "Zwei Punkte für den Abstand antippen"
        visible = points.filter { project.crop.contains($0.p) }
        revision = UUID()
        note = ""
    }
    func export(_ format: String) {
        busy = true
        let snapshot = project, data = points
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result<URL,Error> {
                if format == "E57" { return try snapshot.e57(data) }
                return try snapshot.export(data, ply: format == "PLY")
            }
            DispatchQueue.main.async {
                busy = false
                do { file = SharedFile(url: try result.get()) } catch { note = error.localizedDescription }
            }
        }
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if !visible.isEmpty {
                    Viewer(points: visible, bounds: project.extent, measurement: $measurement).id(revision)
                        .frame(height: 340).clipShape(RoundedRectangle(cornerRadius: 20))
                }
                Text(measurement).font(.footnote).foregroundStyle(.mint)
                Text("\(visible.count.formatted()) von \(project.count.formatted()) Punkten")
                    .font(.subheadline.monospacedDigit())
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
                    HStack {
                        Button("E57") { export("E57") }
                        Button("PTS") { export("PTS") }
                        Button("RGB-PLY") { export("PLY") }
                    }.buttonStyle(.borderedProminent).disabled(visible.isEmpty)
                }
                Text("Für Revit zuerst E57 oder PTS in ReCap indexieren. Maßstab in Metern, Z nach oben.").font(.footnote).foregroundStyle(.secondary)
                if busy { ProgressView() }
                Text(note).font(.footnote)
            }.padding()
        }.navigationTitle(project.name).navigationBarTitleDisplayMode(.inline)
        .disabled(busy || storage.working)
        .task {
            do { points = try project.load(); update() } catch { note = error.localizedDescription }
        }
        .sheet(item: $file) { Share(url: $0.url) }
    }
}
