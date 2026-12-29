import SwiftUI
import ARKit
import QuickLook

struct Live: UIViewRepresentable {
    let scanner: Scanner
    func makeUIView(context: Context) -> SCNView { scanner.view }
    func updateUIView(_ uiView: SCNView, context: Context) {}
}

struct ScannerHome: View {
    @StateObject private var storage = Storage()
    @Environment(\.scenePhase) private var phase
    @State private var cycle = UUID()
    @State private var automaticDepth = false
    @State private var allowFallback = true
    @State private var library = false
    @State private var saved: Project?
    @State private var finishedScan:UUID?
    @State private var recovered = false
    @State private var recoveryError = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if recovered && !library && saved == nil {
                Capture(forceDirect:automaticDepth,openLibrary: { library = true }, reset: { cycle = UUID() },
                        switchSensor: { automatic in
                    if automatic && !allowFallback { return }
                    automaticDepth = automatic
                    allowFallback = false
                    cycle = UUID()
                },allowFallback:allowFallback,openDocument:{ saved=$0 }) { project in
                    storage.backupIfEnabled(project)
                    automaticDepth = false
                    allowFallback = true
                    finishedScan=project.id
                    saved = project
                }.id(cycle).environmentObject(storage)
            } else { ProgressView() }
            if storage.incomingCount>0 {
                ProgressView("Projekt wird geladen …").padding(20)
                    .background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
                    .allowsHitTesting(false)
            }
        }
        .onOpenURL { url in storage.restore(url,open:true) }
        .alert("Datei konnte nicht geöffnet werden",isPresented:Binding(
            get:{storage.openingError != nil},set:{if !$0 {storage.openingError=nil}}
        )) {Button("OK"){storage.openingError=nil}} message:{Text(storage.openingError ?? "")}
        .task {
            guard !recovered else { return }
            do {
                try await Task.detached(priority: .userInitiated) {
                    DrivePackage.discardStaleStaging()
                    try Draft.recover()
                }.value
            }
            catch { recoveryError = true }
            recovered = true
            storage.resumeDrive()
        }
        .onChange(of:phase) { _,next in
            if recovered && next == .active {storage.resumeDrive()}
        }
        .alert("Ein unterbrochener Scan konnte nicht geladen werden.", isPresented: $recoveryError) { Button("OK") {} }
        .fullScreenCover(isPresented: $library) {
            Library().environmentObject(storage)
        }
        .fullScreenCover(item: $saved) { project in
            NavigationStack {
                Editor(project:project,buildMesh:finishedScan==project.id)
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
    @EnvironmentObject private var documents:Storage
    let completed: (Project) -> Void
    let openDocument:(Project)->Void
    let switchSensor: (Bool) -> Void
    let allowFallback: Bool
    @StateObject private var scanner: Scanner

    init(forceDirect: Bool,openLibrary: @escaping () -> Void,reset: @escaping () -> Void,
         switchSensor: @escaping (Bool) -> Void,allowFallback: Bool,openDocument:@escaping (Project)->Void,
         completed: @escaping (Project) -> Void) {
        self.openLibrary = openLibrary
        self.openDocument=openDocument
        self.reset = reset
        self.switchSensor = switchSensor
        self.allowFallback = allowFallback
        self.completed = completed
        _scanner = StateObject(wrappedValue:Scanner(forceDirect:forceDirect))
    }
    @AppStorage("objectRadius") private var radius = 1.0
    @AppStorage("autoPhotoTexture") private var autoPhotoTexture=true
    @AppStorage("finishAfterStop") private var finishAfterStop=false
    @AppStorage("alignRoomAxes") private var alignRoom=true
    @AppStorage("roomMode") private var room = true
    @AppStorage("personMask") private var person=false
    @AppStorage("scanRange") private var range=5.0
    @AppStorage("minDepthQuality") private var minimum=1
    @AppStorage("scanCoverStyle") private var coverStyle=CoverStyle.quality
    @AppStorage("scanFraming") private var framing=CameraFraming.wide
    @AppStorage("liveCoverage") private var coverage=true
    @State private var options = false
    @State private var editControl:ScanOptions.Adjustment?
    @State private var adjustmentFrame=CGRect.zero
    @State private var requestedSensor:Bool?
    @State private var guidance = false
    @State private var detent = PresentationDetent.medium
    @State private var station = false
    @State private var discard = false
    @AppStorage("directLiDAR") private var direct = false
    @AppStorage("darkFallback") private var fallback = true
    @AppStorage("trackingFeedback") private var feedback = true
    @AppStorage("showMapOptional") private var map = false
    @AppStorage("orbitOverview") private var orbitOverview = true
    @AppStorage("forceGray") private var forceGray = false
    @AppStorage("depthFilter") private var depthFilter = DepthFilter.automatic
    @AppStorage("adaptiveRoom") private var adaptiveRoom = true
    @AppStorage("scanSpacing") private var spacing = 0.01
    @AppStorage("subjectVision") private var useVision = true
    @AppStorage("frequency") private var frequency = 2
    @AppStorage("lampLevel") private var level = 0.5
    @Environment(\.scenePhase) private var phase

    private var subject:ScanSubject {
        room ? .room:person && !scanner.direct ? .person:.object
    }
    private func configure() {
        scanner.configure(range:Float(range),minimum:minimum,coverage:coverage,style:coverStyle.rawValue)
    }
    private var adjustments:AnyView {
        if scanner.active {
            return AnyView(ScanStatus(scanner:scanner,coverage:$coverage,style:$coverStyle,subject:subject,range:range))
        }
        let mode=Binding<ScanSubject>(get:{subject},set:{ value in
            room=value == .room
            person=value == .person
            if !room {station=false}
        })
        return AnyView(ScanOptions(spacing:$spacing,distance:$range,minimum:$minimum,subject:mode,
                                   filter:$depthFilter,direct:scanner.direct,active:$editControl))
    }

    private var fixed: Bool { scanner.direct && room && station }
    private var ready: Bool { scanner.ready && (!fixed || scanner.health.orientation) }
    private var viewfinder: some View {
        ZStack {
            CameraWindow(scanner:scanner,framing:framing,coverage:coverage)
            ViewfinderShade()
            ScanControls(active: scanner.active, paused: scanner.paused, pointsOnly: scanner.pointsOnly, depthOnly:scanner.grayscale,
                         room: room, ready: scanner.active || ready,
                         primary: shutter, left: {
                if scanner.active { scanner.togglePause() } else { openLibrary() }
            }, right: {
                if scanner.active { scanner.togglePoints() } else { detent = .medium; options = true }
            }, select: { room = $0 }, unavailable: { guidance = true },adjustment:adjustments)
            VStack {
                LightBar(scanner:scanner,lamp:scanner.lamp,level:level,fixed:fixed)
                if map, scanner.active, let guide = scanner.scanMap, !scanner.pointsOnly {
                    HStack { ScanGuide(map:guide); Spacer() }
                }
                Spacer()
            }.padding(.top,8).padding(.horizontal,18)
            if scanner.timeout && !scanner.active && !scanner.ready && !scanner.permissionDenied {
                if scanner.previewOnly {
                    VStack {
                        Spacer()
                        Button { guidance = true } label: {
                            Label("Vorschau · Kalibrierung prüfen",systemImage:"questionmark.circle")
                            .font(.footnote.bold()).padding(12)
                            .background(.black.opacity(0.76),in:Capsule())
                        }.padding(.bottom,300)
                    }
                } else {
                    stalled
                }
            }
            if scanner.busy { ProgressView().padding(20).background(.regularMaterial, in: Circle()) }
        }
    }

    private var captureSession: some View {
        viewfinder.disabled(scanner.busy)
        .coordinateSpace(name:"camera-hit")
        .onPreferenceChange(AdjustmentBounds.self) {adjustmentFrame=$0}
        .simultaneousGesture(SpatialTapGesture(coordinateSpace:.named("camera-hit")).onEnded {value in
            if editControl != nil && !adjustmentFrame.contains(value.location) {editControl=nil}
        })
        .onAppear {
            #if targetEnvironment(simulator) && DEBUG
            if Fixture.mode=="rangePanel" {editControl = .range}
            if Fixture.mode=="sensorOptions" {options=true}
            #endif
            configure()
            scanner.setOverview(map && orbitOverview)
            scanner.prepare()
        }
        .task(id:documents.received?.id) {
            guard let item=documents.received else {return}
            documents.received=nil
            // Never interrupt a running scan or replace an open options panel.
            // If either is active, the fresh copy is already in Projects.
            guard !scanner.active,!scanner.busy,!options,!guidance,
                  FileManager.default.fileExists(atPath:item.folder.appendingPathComponent("project.json").path)
            else {return}
            scanner.close()
            openDocument(item)
        }
        #if targetEnvironment(simulator) && DEBUG
        .onChange(of:scanner.fixtureStop) {_,done in if done {shutter()} }
        #endif
    }

    private var configured: some View {
        captureSession
        .onChange(of:range) { _,_ in configure() }
        .onChange(of:minimum) { _,_ in configure() }
        .onChange(of:coverage) { _,_ in configure() }
        .onChange(of:coverStyle) { _,_ in configure() }
        .onChange(of:map) { _, enabled in scanner.setOverview(enabled && orbitOverview) }
        .onChange(of:orbitOverview) { _, enabled in scanner.setOverview(map && enabled) }
        .onDisappear { scanner.close() }
        .onChange(of:phase) { _, state in
            if state == .background {
                scanner.lamp.stop()
                scanner.interruptCapture()
            }
            if state == .active {
                if scanner.permissionDenied {reset()} else {scanner.returnedToApp()}
            }
        }
        .onChange(of:scanner.switchSuggested) { _, _ in attemptFallback() }
        .onChange(of:options) { _, opened in
            if opened {editControl=nil}
            attemptFallback()
        }
        .onChange(of:guidance) { _, opened in
            if opened {editControl=nil}
            attemptFallback()
        }
        .onChange(of:depthFilter) { _, value in scanner.setFilter(value) }
        .onChange(of:forceGray) { _, value in scanner.setGray(value) }
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section("Kamera") {
                    Picker("Aufnahmemodus",selection:Binding<Bool>(
                        get:{requestedSensor ?? scanner.direct},
                        set:{ target in
                            guard target != scanner.direct else {return}
                            requestedSensor=target
                            options=false
                        })) {
                            Text("Automatisch").tag(false)
                            Text("LiDAR S/W").tag(true)
                        }.pickerStyle(.segmented).accessibilityIdentifier("scan.sensor")
                    Picker("Bildausschnitt",selection:$framing) {
                        ForEach(CameraFraming.allCases,id:\.self) {Text($0.description).tag($0)}
                    }
                    NavigationLink {
                        SensorPanel(scanner:scanner,version:appVersion,fixed:fixed)
                            .onAppear { detent = .large }
                    } label: {
                        Label("Sensorcheck und Hilfe",systemImage:"waveform.path.ecg")
                    }
                }
                Section {
                    PaletteControls()
                    Toggle("Abdeckung farbig anzeigen",isOn:$coverage)
                    if coverage {
                        Picker("Einfärbung",selection:$coverStyle) {
                            ForEach(CoverStyle.allCases,id:\.self) {Text($0.name).tag($0)}
                        }.pickerStyle(.segmented)
                        CoverageKey(style:coverStyle)
                    }
                } header:{Text("Darstellung")} footer:{
                    Text("Die Farben gelten nur für die Vorschau.")
                }
                Section {
                    Picker("Objektradius", selection: $radius) {
                        Text("0,5 m").tag(0.5)
                        Text("1 m").tag(1.0)
                        Text("2 m").tag(2.0)
                    }.pickerStyle(.segmented)
                } header: { Text("Objekt") } footer: {
                    Text("Der Radius beginnt am anvisierten Punkt. Wähle genug Platz für die Rückseite. Im Raum gilt die eingestellte Reichweite. Personen brauchen Kameralicht. Bei fehlender Personenmaske pausiert die Erfassung.")
                }
                if scanner.direct {
                    Section {
                        Picker("LiDAR-Glättung",selection:$depthFilter) {
                            ForEach(DepthFilter.allCases,id:\.self) { mode in Text(mode.rawValue).tag(mode) }
                        }.pickerStyle(.segmented)
                        LabeledContent("Aktuell",value:scanner.filtered ? "Mit Glättung":"Ohne Glättung")
                    } header:{ Text("LiDAR-Glättung") } footer:{
                        Text("Glättung kann Lücken füllen, bei Bewegung aber Kanten verwischen. Auto versucht es vor dem Start ohne Glättung, falls über längere Zeit zu wenige Tiefenwerte ankommen.")
                    }
                }
                if scanner.direct && room {
                    Section {
                        Toggle("Standscan",isOn:$station)
                    } footer: {
                        Text("Nur vom festen Standort, am besten auf einem Stativ. Die Kamera langsam um die eigene Achse drehen. Die App prüft überlappende Tiefenbilder. Seitliche Bewegung vor glatten Wänden kann sie nicht zuverlässig erkennen. Zum Gehen ausschalten.")
                    }
                }
                Section("Licht und Aufnahme") {
                    Picker("Lichtstärke",selection:$level) {
                        Text("20 %").tag(0.2)
                        Text("50 %").tag(0.5)
                        Text("100 %").tag(1.0)
                    }.pickerStyle(.segmented)
                    Toggle("Bei Dunkelheit oder Bildausfall zu LiDAR wechseln",isOn:$fallback)
                    Toggle("Scanübersicht anzeigen",isOn:$map)
                    if map {
                        Picker("Ansicht",selection:$orbitOverview) {
                            Text("3D").tag(true)
                            Text("Karte").tag(false)
                        }.pickerStyle(.segmented)
                        Text("Im 3D-Fenster zum Drehen wischen, mit zwei Fingern zoomen und zum Zurücksetzen doppelt tippen. ")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Toggle("Haptik bei Trackingverlust und Rückkehr",isOn:$feedback)
                    if !scanner.direct {
                        Toggle("Auch bei Licht Tiefe in S/W anzeigen",isOn:$forceGray)
                    }
                    Toggle("Objekt mit Vision freistellen",isOn:$useVision).disabled(subject != .object || scanner.direct)
                    Text("Ein kleinerer Punktabstand speichert mehr Punkte. Die tatsächliche Genauigkeit hängt von Abstand, Licht und Oberfläche ab.").font(.footnote)
                    if room {
                        Toggle("Raster für große Räume anpassen",isOn:$adaptiveRoom)
                        if adaptiveRoom {
                            Text("Bei langen Scans vergrößert sich der Punktabstand schrittweise bis 80 mm. Gespeicherte Einzelbilder behalten die ursprüngliche Tiefenauflösung.").font(.footnote)
                        }
                    }
                    Text("Im Dunkeln zeigt „Automatisch“ die Tiefe in Graustufen. „LiDAR S/W“ nutzt den Tiefensensor direkt. Langsam an Kanten entlang bewegen. Eine einzelne glatte Fläche gibt zu wenig Halt.").font(.footnote)
                }
                Section {
                    Toggle("Nach Stopp vollständig berechnen",isOn:$finishAfterStop)
                    Toggle("Fototextur beim Berechnen",isOn:$autoPhotoTexture)
                        .disabled(scanner.direct)
                    Picker("Bilder pro Sekunde",selection:$frequency) {
                        Text("Manuell").tag(0)
                        Text("1 / s").tag(1)
                        Text("2 / s").tag(2)
                        Text("4 / s").tag(4)
                    }.pickerStyle(.segmented)
                } header: { Text("Einzelbilder und Tiefendaten") } footer: {
                    Text("Bei „Manuell“ wird nur mit der Kamerataste oben links ein Bild gesichert. Sie funktioniert auch zusätzlich zu den automatischen Aufnahmen. „Automatisch“ sichert unbeschnittene Kamerabilder als JPEG, der direkte LiDAR-Modus speichert S/W-Tiefenbilder als PNG. Bilder können auch Personen und Hintergründe außerhalb des Zuschnitts zeigen.")
                }
                Section("Projektdaten") {
                    LabeledContent("Standort", value: scanner.accuracy.map { "± \(Int($0)) m" } ?? "Nicht verfügbar")
                    if room && !fixed {
                        Toggle("Boden und Wände ausrichten",isOn:$alignRoom)
                    }
                    LabeledContent("Ursprung",value:room && !fixed && alignRoom ? "Boden, falls erkannt":"Kamera bei Scanstart")
                    LabeledContent("RaumScan",value:appVersion)
                }
            }.navigationTitle("Optionen")
            .toolbar { Button("Fertig") { options = false } }
        }.presentationDetents([.medium, .large],selection:$detent)
    }

    var body: some View {
        configured
        .sheet(isPresented:$guidance) {
            NavigationStack {
                SensorPanel(scanner:scanner,version:appVersion,fixed:fixed)
                    .toolbar { Button("Fertig") { guidance = false } }
            }
        }
        .sheet(isPresented:$options,onDismiss:changeSensor) {settings}
        .confirmationDialog("Aufnahme ohne Punkte verwerfen?", isPresented: $discard) {
            Button("Verwerfen", role: .destructive) { scanner.discard(done: reset) }
        }
        .alert("RaumScan", isPresented: Binding(get: { scanner.error != nil }, set: { if !$0 { scanner.error = nil } })) {
            Button("OK") { scanner.error = nil }
        } message: { Text(scanner.error ?? "") }
    }

    private var stalled:some View {
        VStack(spacing:10) {
            Text(scanner.advice.title).font(.headline)
            Text(scanner.advice.suggestion(direct:scanner.direct))
                .font(.footnote).multilineTextAlignment(.center)
            Button(scanner.direct ? "LiDAR neu starten" : "LiDAR S/W starten") {
                scanner.close()
                if scanner.direct { reset() }
                else {
                    direct = true
                    switchSensor(false)
                }
            }.primaryControl()
            Button("Sensorcheck und Hilfe") { guidance=true }.font(.subheadline)
        }.padding(17).frame(maxWidth:310).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:20))
    }

    private func changeSensor() {
        guard let target=requestedSensor else {return}
        requestedSensor=nil
        guard target != scanner.direct,!scanner.active else {return}
        scanner.close()
        if !target {forceGray=false}
        direct=target
        switchSensor(false)
    }

    private func attemptFallback() {
        guard requestedSensor == nil, scanner.switchSuggested, fallback, allowFallback, !options, !guidance, !scanner.permissionDenied,
              !scanner.active, !scanner.direct, !scanner.lamp.on, !scanner.ready else { return }
        scanner.close()
        switchSensor(true)
    }

    private var appVersion: String {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "–"
        let build = bundle.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "–"
        return version+" · Build "+build
    }

    private func shutter() {
        editControl=nil
        if !scanner.active {
            guard ready else {return}
            let person=subject == .person
            let extent=person ? max(1.35,Float(radius)):Float(radius)
            scanner.start(radius:room ? nil:extent,spacing:Float(spacing),vision:useVision,
                          frequency:frequency,adaptive:adaptiveRoom,station:fixed,
                          maxRange:Float(range),minimum:minimum,person:person)
        } else if scanner.count == 0 {
            discard = true
        } else { scanner.save(alignRoom:room && !fixed && alignRoom,done: completed) }
    }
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

enum ScanExport: String {
    case preview, ar = "AR", usdz = "USDZ", glb = "GLB", obj = "OBJ", video = "MP4", ifc = "IFC4"
    case e57 = "E57", ply = "PLY", pts = "PTS", archive, pointsOnly
    var requiresSurface: Bool {
        switch self {
        case .e57,.ply,.pts,.archive,.pointsOnly: return false
        default: return true
        }
    }
}

struct Editor: View {
    @Environment(\.scanPalette) private var palette
    @EnvironmentObject var storage: Storage
    @State var project: Project
    @State private var points = [Point]()
    @State private var visible = [Point]()
    @State private var revision = UUID()
    @State private var file: SharedFile?
    @State private var note = ""
    @State private var busy = false
    @State private var history=false
    @State private var quality=ModelQuality.standard
    @State private var replayQuality:ModelQuality?
    @State private var reframe=0
    @State private var loadedID: UUID?
    @State private var retained = false
    @State private var surface: ScanModel?
    @State private var viewingMesh = false
    @AppStorage("autoPhotoTexture") private var autoPhotoTexture=true
    @AppStorage("finishAfterStop") private var finishAfterStop=false
    @State private var showTools=false
    @State private var movieProgress: Double?
    @State private var focus=false
    @State private var intermediate:ScanModel?
    @State private var makingPreview=false
    @State private var queuedModel=false
    @State private var calculating=false
    @State private var committingModel=false
    @State private var calculationID=UUID()
    // Present all inputs together. A Boolean and separate state read only
    // inside a sheet can deliver the previous crop or the initial 0 mm.
    private struct CalculationRequest: Identifiable {
        let id=UUID()
        let height: Double
        let plan: PrintSettings?
        let quality: ModelQuality
        let photos: Bool
        let hasPhotos: Bool
    }
    @State private var calculationOptions:CalculationRequest?
    @State private var startAfterOptions=false
    @State private var solidPlan:PrintSettings?
    @State private var printJob:PrintJob?
    @State private var replayPrint:PrintRecord?
    @State private var filmSheet=false
    @State private var isolating=false
    @State private var shareProject=false
    @State private var drive=false
    @State private var transientArchive:URL?
    @State private var splats = false
    @State private var pictures = false
    @State private var reference = false
    @State private var alignment = false
    @State private var clipping=false
    @State private var processing=false
    @State private var placing=false
    @State private var cleanup = false
    @State private var surveying = false
    @State private var checkingSurface = false
    @State private var arURL: URL?
    @State private var register = false
    @State private var plan = false
    @State private var loading = true
    @State private var operation: Task<Void,Never>?
    @State private var editingName = false
    @State private var newName = ""
    @State private var activity = ""
    @State private var measurement = "Zwei Punkte für den Abstand antippen"
    @AppStorage("hidePointBacks") private var hideBacks=true
    @State private var showQuality=false
    @State private var buildMesh:Bool
    init(project:Project,buildMesh:Bool=false) {
        _project=State(initialValue:project)
        _buildMesh=State(initialValue:buildMesh)
    }
    func update() {
        surface = nil
        intermediate=nil
        retained = false
        viewingMesh = false
        measurement = "Zwei Punkte für den Abstand antippen"
        visible = points.filter { project.crop.contains($0.p) }
        revision = UUID()
        note = ""
    }
    func export(_ format: ScanExport) {
        guard !busy && !visible.isEmpty else { return }
        busy = true
        note = ""
        let snapshot = project, data = visible
        let cached = surface
        let needsMesh = format.requiresSurface
        makingPreview = format == .preview && snapshot.meshRecipe==nil && cached==nil
        if needsMesh && cached == nil && snapshot.meshRecipe != nil {
            activity = "Modell wiederherstellen"
            movieProgress = 0
        } else { activity = needsMesh && cached == nil ? "Oberfläche wird berechnet" : "Export läuft" }
        operation = Task { @MainActor in
            defer {
                busy=false
                movieProgress=nil
                operation=nil
                makingPreview=false
                if queuedModel {
                    queuedModel=false
                    if snapshot.id==project.id {calculateModel()}
                }
            }
            do {
                if needsMesh {
                    let model: ScanModel
                    if let cached { model = cached }
                    else {
                        let worker = Task.detached(priority: .userInitiated) {
                            let value: ScanModel
                            if let recipe=snapshot.meshRecipe {
                                let result=try recipe.calculate(points:data,project:snapshot) { name,progress in
                                    Task { @MainActor in if busy { activity=name; movieProgress=progress } }
                                }
                                value=result.model
                            } else {
                                value=try ScanModel(data,voxel:snapshot.voxelSize ?? 0.01)
                            }
                            try Task.checkCancellation()
                            return (value,value.remember(snapshot))
                        }
                        let generated = try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                        try Task.checkCancellation()
                        model = generated.0
                        retained = generated.1
                        surface = model
                        project.describeVersion(pitch:model.pitch,faces:model.triangles,
                                                photos:model.photoCount,coverage:model.photoCoverage)
                        if project.meshRecipe==nil,quality == .standard,!queuedModel {quality=suggestedQuality(project)}
                    }
                    if format == .preview {
                        #if targetEnvironment(simulator) && DEBUG
                        if Fixture.mode=="finish" {
                            let images=try snapshot.frames()
                            let poses=try images.map{try $0.header().cameraToScan}
                            let start=snapshot.scanAxes?.origin ?? .zero
                            let aligned=poses.allSatisfy { m in
                                let shift=V(m[12],m[13],m[14])-start
                                return (shift*shift).sum()<0.000064
                            }
                            guard poses.count>=2,aligned,
                                  model.triangles>1000,retained,snapshot.hasViewData==true else {
                                throw RecordIssue.corrupt
                            }
                            let report=try DriveReport(snapshot)
                            guard let trace=report.capture,trace.valid,
                                  let stats=trace.windows.first?.alignment,
                                  stats.adjustments>0,stats.residualAfterMicrons<stats.residualBeforeMicrons,
                                  stats.confirmed>0 else {throw RecordIssue.corrupt}
                            let folder=Project.root.appendingPathComponent("export")
                            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                            try report.data().write(to:folder.appendingPathComponent("Registration.json"))
                            Fixture.report("One stop · \(snapshot.count) refined · \(poses.count) corrected depth images · \(model.triangles) triangles stored · \(stats.adjustments) adjustments logged")
                        }
                        #endif
                        viewingMesh = true
                        #if targetEnvironment(simulator) && DEBUG
                        if Fixture.mode=="printOptions" {
                            solidPlan=PrintSettings(height:110,stand:true,detail:2)
                            configureModel()
                            return
                        }
                        if Fixture.mode=="firstModel" || Fixture.mode=="toolDrawer" || Fixture.mode=="refit" {
                            guard surface != nil,retained,project.meshRecipe==nil else {throw RecordIssue.corrupt}
                            if Fixture.mode=="toolDrawer" {showTools=true;return}
                            Fixture.report("Fast surface · \(model.triangles) triangles · ready for primary action")
                        }
                        #endif
                        return
                    }
                    let url: URL
                    if format != .video {
                        activity = format.rawValue+" wird geschrieben"
                        url = try await Task.detached(priority:.userInitiated) {
                            switch format {
                            case .usdz,.ar: return try model.usdz()
                            case .glb: return try model.glb()
                            case .obj: return try model.obj()
                            case .ifc:
                                let file = try exportURL("ifc")
                                try IFCReference.write(model.mesh,to:file,name:snapshot.name)
                                return file
                            default: throw ModelError.modelFile
                            }
                        }.value
                    } else {
                        activity = "360°-Video wird erstellt"
                        movieProgress = 0
                        url = try await Turntable.write(model:model) { value in
                            Task { @MainActor in if busy { movieProgress = value } }
                        }
                    }
                    try Task.checkCancellation()
                    if format == .ar { arURL = url } else { file = SharedFile(url:url) }
                } else {
                    let worker = Task.detached(priority:.userInitiated) { () throws -> URL in
                        if format == .archive || format == .pointsOnly {
                            let url=try exportURL("raumscan")
                            do {
                                if format == .archive {
                                    try ProjectBackup.write(snapshot,to:url)
                                    try ProjectBackup.readArchive(url,comparing:snapshot)
                                } else {
                                    try ProjectBackup.writeVisible(data,voxel:snapshot.voxelSize,to:url)
                                }
                                try Task.checkCancellation()
                                return url
                            } catch {
                                try? FileManager.default.removeItem(at:url)
                                throw error
                            }
                        }
                        if format == .e57 { return try snapshot.e57(data) }
                        return try snapshot.export(data, ply: format == .ply)
                    }
                    let url=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                    if format == .archive || format == .pointsOnly {
                        if Task.isCancelled {try? FileManager.default.removeItem(at:url);throw CancellationError()}
                        transientArchive=url
                    }
                    try Task.checkCancellation()
                    file = SharedFile(url:url)
                }
            } catch is CancellationError { note = format == .preview ? "Punktwolke bleibt gesichert":"Export abgebrochen" }
            catch {
                note = error.localizedDescription
                #if targetEnvironment(simulator) && DEBUG
                if ["finish","quickResult","firstModel","printOptions","toolDrawer","fullModel","focus","timeline","restoreStep","refit"].contains(Fixture.mode ?? "") {Fixture.report(note,error:true)}
                #endif
            }
        }
    }

    /// The button is available during the automatic preview too. A tap
    /// starts the full job after the current geometry has left the worker.
    @MainActor private func calculateModel() {
        guard !visible.isEmpty,!calculating else {return}
        if busy {
            guard makingPreview else {return}
            queuedModel=true
            return
        }
        if let plan=solidPlan {
            openPrint(plan,crop:project.crop)
            return
        }
        let doc=project,data=visible,paint=autoPhotoTexture,wanted=quality
        let fast=surface
        let token=UUID()
        calculationID=token
        busy=true
        calculating=true
        showTools=false
        focus=false
        intermediate=nil
        showQuality=false
        viewingMesh=fast != nil
        note=""
        activity="Oberfläche vorbereiten"
        movieProgress=0
        operation=Task { @MainActor in
            defer {
                committingModel=false
                intermediate=nil
                if surface==nil {viewingMesh=false}
                calculating=false
                busy=false
                operation=nil
                movieProgress=nil
            }
            do {
                let worker=Task.detached(priority:.userInitiated) {
                    if fast==nil {
                        do {
                            let preview=try ScanModel(data,voxel:doc.voxelSize ?? 0.01)
                            try Task.checkCancellation()
                            Task { @MainActor in
                                guard calculating,calculationID==token,project.id==doc.id,intermediate==nil else {return}
                                intermediate=preview
                                viewingMesh=true
                            }
                        } catch ModelError.noSurface {}
                    }
                    return try FinalReconstruction.build(doc,points:data,paint:paint,quality:wanted,onGeometry:{ geometry in
                        Task { @MainActor in
                            guard calculating,calculationID==token,project.id==doc.id,!committingModel else {return}
                            intermediate=geometry
                            viewingMesh=true
                            #if targetEnvironment(simulator) && DEBUG
                            if Fixture.mode=="fullModel" {
                                let marker=Project.root.appendingPathComponent("fine.rendered")
                                try? Data("fine geometry".utf8).write(to:marker,options:.atomic)
                            }
                            #endif
                        }
                    }) { label,p in
                        Task { @MainActor in
                            guard calculating,calculationID==token,project.id==doc.id,p>=(movieProgress ?? 0) else {return}
                            activity=label
                            movieProgress=p
                        }
                    }
                }
                let result=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                try Task.checkCancellation()
                guard doc.id==project.id else {throw CancellationError()}
                committingModel=true
                intermediate=result.model
                viewingMesh=true
                activity="Modell sichern"
                movieProgress=0.98
                var changed=doc
                changed.prepareVersions(pitch:fast?.pitch,faces:fast?.triangles,photos:fast?.photoCount,
                                        coverage:fast?.photoCoverage,fused:(fast?.fusedViews ?? 0)>0)
                changed.addResult(result.recipe,pitch:result.model.pitch,faces:result.model.triangles,
                                  photos:result.model.photoCount,coverage:result.model.photoCoverage,before:result.originalCount)
                let saved=changed
                let kept=try await Task.detached(priority:.userInitiated) {
                    try saved.save()
                    return result.model.remember(saved)
                }.value
                guard project.id==doc.id else {return}
                project=saved
                surface=result.model
                retained=kept
                viewingMesh=true
                showQuality=false
                quality=suggestedQuality(saved)
                note=kept ? "":"Berechnung gespeichert · Modell wird bei Bedarf neu aufgebaut"
                storage.backupIfEnabled(saved)
                #if targetEnvironment(simulator) && DEBUG
                if ["fullModel","quickResult","focus","timeline","restoreStep"].contains(Fixture.mode ?? "") {
                    guard kept,let restored=ScanModel.restore(saved,points:data),restored.triangles==result.model.triangles,
                          restored.photoCount>0,restored.fusedViews>1 else {throw RecordIssue.corrupt}
                    if Fixture.mode=="focus" {focus=true}
                    if Fixture.mode=="timeline" || Fixture.mode=="restoreStep" {
                        let found=try Project.list().first {$0.id==saved.id}
                        guard let entries=found?.versions,entries.map(\.stage)==[.points,.preview,.depth,.geometry,.texture],
                              found?.validVersions==true,let step=entries.first(where:{$0.stage == .geometry}) else {throw VersionError.invalid}
                        if Fixture.mode=="restoreStep" {
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds:500_000_000)
                                restoreVersion(step.id)
                            }
                            return
                        }
                        history=true
                        return
                    }
                    Fixture.report("One button · \(restored.fusedViews) depth views · \(restored.triangles) faces · \(restored.photoCount) photos · saved")
                }
                #endif
            } catch is CancellationError {
                note="Berechnung abgebrochen · Scan ist gespeichert"
            } catch {
                note=error.localizedDescription
                #if targetEnvironment(simulator) && DEBUG
                if ["fullModel","quickResult","focus","timeline","restoreStep"].contains(Fixture.mode ?? "") {Fixture.report(note,error:true)}
                #endif
            }
        }
    }

    @MainActor private func restoreVersion(_ id:UUID) {
        guard !busy,!loading else {return}
        solidPlan=nil
        if project.selectedVersion==id {
            showQuality=false
            showTools=false
            if project.currentVersion?.stage == .points {viewingMesh=false}
            else if surface != nil {viewingMesh=true}
            else {export(.preview)}
            return
        }
        let input=project,data=points,token=UUID()
        calculationID=token
        busy=true
        calculating=true
        showTools=false
        focus=false
        note=""
        activity="Stand wiederherstellen"
        movieProgress=0
        operation=Task { @MainActor in
            defer {
                committingModel=false
                calculating=false
                busy=false
                operation=nil
                movieProgress=nil
            }
            do {
                let worker=Task.detached(priority:.userInitiated) {
                    try RestoredVersion.build(id,in:input,points:data) { name,p in
                        Task { @MainActor in
                            guard calculating,calculationID==token,!committingModel else {return}
                            activity=name
                            movieProgress=p*0.94
                        }
                    }
                }
                let result=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                try Task.checkCancellation()
                guard input.id==project.id else {throw CancellationError()}
                committingModel=true
                activity="Stand sichern"
                movieProgress=0.98
                let stored=try await Task.detached(priority:.userInitiated) {
                    try result.project.save()
                    return result.model?.remember(result.project) ?? false
                }.value
                guard project.id==input.id else {return}
                if result.project.crop != input.crop {revision=UUID()}
                project=result.project
                visible=result.visible
                surface=result.model
                viewingMesh=result.model != nil
                retained=stored
                showQuality=false
                quality=suggestedQuality(project)
                storage.backupIfEnabled(result.project)
                #if targetEnvironment(simulator) && DEBUG
                if Fixture.mode=="restoreStep" {
                    let saved=try Project.list().first {$0.id==input.id}
                    guard let model=result.model,model.photoCount==0,saved?.currentVersion?.stage == .geometry,
                          saved?.versions?.last?.stage == .texture,stored else {throw VersionError.invalid}
                    Fixture.report("Previous surface restored and saved · later texture retained · \(model.triangles) faces")
                }
                #endif
            } catch is CancellationError {} catch {
                note=error.localizedDescription
                #if targetEnvironment(simulator) && DEBUG
                if Fixture.mode=="restoreStep" {Fixture.report(note,error:true)}
                #endif
            }
        }
    }

    @MainActor private func replayOriginals() {
        guard !busy,!loading,project.usedFrameCount>0 else {return}
        let input=project,wanted=quality,token=UUID()
        calculationID=token
        busy=true
        calculating=true
        note=""
        activity="Messpunkte ausrichten"
        movieProgress=0
        operation=Task { @MainActor in
            var opened:Project?
            defer {
                calculating=false
                busy=false
                operation=nil
                movieProgress=nil
                if let opened {
                    buildMesh=true
                    replayQuality=wanted
                    project=opened
                    storage.backupIfEnabled(opened)
                }
            }
            do {
                let worker=Task.detached(priority:.userInitiated) {
                    try input.rebuildOriginals(quality:wanted) { p in
                        Task { @MainActor in
                            guard calculating,calculationID==token else {return}
                            movieProgress=p
                        }
                    }
                }
                let next=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                if Task.isCancelled || input.id != project.id {
                    // Only a new, never-presented working copy can be discarded.
                    if next.id != input.id && next.parentProjectID==input.id {
                        try? FileManager.default.removeItem(at:next.folder)
                    }
                    throw CancellationError()
                }
                opened=next
            } catch is CancellationError {} catch {note=error.localizedDescription}
        }
    }

    private func suggestedQuality(_ item:Project)->ModelQuality {
        if let recipe=item.meshRecipe {return (recipe.quality ?? .standard).next}
        if (item.voxelSize ?? 0)>0.025 || (item.currentVersion?.pitch ?? 0)>0.035 {return .fine}
        return .standard
    }

    private func configureModel(forPrint:Bool=false) {
        guard !visible.isEmpty else {return}
        let height=PrintJob.height(visible)
        var plan=solidPlan
        if forPrint && plan==nil {
            if let previous=project.prints?.last(where:{$0.crop==project.crop}) {
                plan=previous.settings
            } else {
                var defaults=PrintSettings.suggested(for:height)
                defaults.detail=max(1,quality.rawValue)
                plan=defaults
            }
        }
        calculationOptions=CalculationRequest(height:height,plan:plan,quality:quality,
                                               photos:autoPhotoTexture,hasPhotos:project.usedFrameCount>0)
    }
    private func openPrint(_ plan:PrintSettings,crop:Bounds,palette:[UInt8]?=nil) {
        let input=crop==project.crop ? visible : points.filter {crop.contains($0.p)}
        guard !input.isEmpty else {note=PrintFailure.empty.localizedDescription;return}
        showTools=false
        let colors=palette ?? project.prints?.last(where:{$0.crop==crop && $0.settings==plan})?.palette
        printJob=PrintJob(points:input,crop:crop,settings:plan,palette:colors)
    }
    @MainActor private func savePrint(_ item:PrintRecord) throws {
        if project.crop==item.crop {solidPlan=item.settings}
        var record=project
        if try record.rememberPrint(item) {
            try record.save()
            project=record
            storage.backupIfEnabled(record)
        }
    }
    private var modelButton:some View {
        let ready=project.meshRecipe != nil
        let title=solidPlan != nil ? "Druckmodell berechnen":(ready ? "Neu berechnen":"3D-Modell berechnen")
        let level=solidPlan.flatMap {ModelQuality(rawValue:$0.detail)} ?? quality
        return HStack(spacing:0) {
            Button {calculateModel()} label:{
                HStack(spacing:8) {
                    Image(systemName:solidPlan != nil ? "printer.fill":(ready ? "arrow.triangle.2.circlepath":"cube.fill"))
                    Text(title).font(.headline.weight(.semibold))
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth:.infinity,minHeight:54)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityIdentifier(ready ? "model.recalculate":"model.calculate")
                .accessibilityHint("Berechnet einen neuen Stand aus den Messdaten.")
            Rectangle().fill(.white.opacity(0.27)).frame(width:1,height:26)
            Button {configureModel()} label:{
                HStack(spacing:7) {
                    Text(level.name).font(.subheadline.bold())
                    Image(systemName:"gearshape").font(.body.weight(.medium))
                }.frame(minWidth:83,minHeight:54).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("Berechnung und 3D-Druck").accessibilityValue(level.name)
                .accessibilityIdentifier("model.quality")
        }.foregroundStyle(.white)
            .background(palette.fill,in:RoundedRectangle(cornerRadius:17))
            .overlay(RoundedRectangle(cornerRadius:17).strokeBorder(palette.ink.opacity(0.42)).allowsHitTesting(false))
    }

    private var displayed:ScanModel? {viewingMesh ? (intermediate ?? surface):nil}

    private var displayMode:some View {
        Menu {
            Button {viewingMesh=false;showQuality=false} label:{Label("Punktwolke",systemImage:"circle.grid.3x3")}
            Button {
                if project.currentVersion?.stage == .points,
                   let preview=project.versions?.first(where:{$0.stage == .preview && $0.crop==project.crop}) {
                    restoreVersion(preview.id)
                } else {export(.preview)}
            } label:{Label(project.meshRecipe == nil ? "Schnelle Oberfläche":"3D-Modell",systemImage:"cube")}
            Button("Einpassen",systemImage:"viewfinder") {reframe+=1}
            Button {splats=true} label:{Label("Gaussian Splatting",systemImage:"sparkles")}
            if !viewingMesh {
                Divider()
                Toggle("Rückseiten ausblenden",isOn:$hideBacks)
                if project.hasViewData==true {Toggle("Messqualität anzeigen",isOn:$showQuality)}
            }
        } label:{
            let title=viewingMesh ? (project.meshRecipe==nil ? "Vorschau":"3D-Modell"):"Punktwolke"
            HStack(spacing:7) {
                Image(systemName:viewingMesh ? "cube":"circle.grid.3x3")
                Text(title)
                Image(systemName:"chevron.down").font(.caption2.weight(.bold))
            }.font(.subheadline.weight(.semibold))
             .foregroundStyle(.white).padding(.horizontal,13).frame(height:44)
             .background(.black.opacity(0.65),in:Capsule())
        }.accessibilityLabel("Ansicht wählen")
    }

    @ViewBuilder private func meshInfo(_ model: ScanModel) -> some View {
        VStack(spacing:8) {
            Text("\(model.triangles.formatted()) Dreiecke · Raster \(Int((model.pitch*1000).rounded())) mm")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if model.fusedViews>0 {
                Text("Aus \(model.fusedViews) Tiefenbildern · auch für den Modellexport")
                    .font(.caption).foregroundStyle(Color.accentColor)
            }
            if model.photoCount>0 {
                Label("\(model.photoCount) Fotos · \(model.photoCoverage) % texturiert",systemImage:"photo.stack.fill")
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.accentColor)
            }
            if retained {
                Menu {
                    Button("Modell aus dem Cache entfernen",systemImage:"trash",role:.destructive) {
                        let id = project.id
                        retained = false
                        Task.detached { ModelCache.shared.remove(id) }
                    }
                    Text("Originalpunkte, Fotos und Exporte bleiben erhalten.")
                } label: {
                    Label("Modell lokal zwischengespeichert",systemImage:"internaldrive.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var exportMenu: some View {
        Menu {
            Section {
                Button("USDZ · direkt teilen",systemImage:"arkit") {export(.usdz)}
                Button("Google Drive",systemImage:"externaldrive") {drive=true}
                Button("MP4 · Filmstudio",systemImage:"film") {filmSheet=true}
                Button("360° · Sofortvideo",systemImage:"video") {export(.video)}
                Button("3D-Druck · 3MF und STL",systemImage:"printer.fill") {configureModel(forPrint:true)}
                Button("Grundriss · PDF, DXF und IFC",systemImage:"square.split.2x2") {plan=true}
            }
            Menu("Weitere 3D-Formate",systemImage:"cube") {
                Button("GLB · glTF 2.0",systemImage:"cube.fill") {export(.glb)}
                Button("OBJ · ZIP mit Textur",systemImage:"archivebox") {export(.obj)}
                Button("IFC4 · 3D-Referenz für BIM",systemImage:"building.2") {export(.ifc)}
                Button("Gaussian Splatting · PLY / SPLAT",systemImage:"sparkles") {splats=true}
            }
            Menu("Punktwolke",systemImage:"circle.grid.3x3") {
                Button("E57 · ReCap / Revit") {export(.e57)}
                Button("PTS · ReCap / Revit") {export(.pts)}
                Button("PLY · RGB") {export(.ply)}
            }
            Menu("Messungen",systemImage:"ruler") {
                Button("Messketten · CSV / DXF") {surveying=true}
                Button("Fläche prüfen · PDF, E57 und CSV") {checkingSurface=true}
            }
            Section {
                if (project.frameCount ?? 0)>0 {
                    Button("Einzelbilder und Tiefen",systemImage:"photo.on.rectangle") {pictures=true}
                }
                Button("RaumScan-Projekt teilen",systemImage:"shippingbox") {shareProject=true}
            }
        } label: { actionTile("Teilen","square.and.arrow.up",highlight:showTools) }
        .menuOrder(.fixed)
    }

    private func tool(_ title: String,_ symbol: String,_ detail: String,_ action: @escaping () -> Void) -> some View {
        Button(action:action) {
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    Image(systemName:symbol).font(.system(size:18,weight:.medium)).foregroundStyle(Color.accentColor)
                    Spacer()
                    Image(systemName:"chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                }.frame(height:22)
                Text(title).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.75)
                Text(detail).font(.caption).lineLimit(2).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }.frame(maxWidth:.infinity,minHeight:72,alignment:.topLeading)
                .padding(12).background(.white.opacity(0.07),in:RoundedRectangle(cornerRadius:16))
        }.buttonStyle(.plain)
    }

    private var toolbox: some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:135),spacing:9)],spacing:9) {
            let measures = project.measurements?.count ?? 0
            let slices = project.sections?.count ?? 0
            tool("Modell bearbeiten","cube","Glätten, reduzieren, Textur") {processing=true}
            tool("3D messen","ruler",measures>0 ? "\(measures) gesichert":"Strecke und Fläche") { surveying = true }
            tool("Grundriss & Schnitt","square.split.2x2",slices>0 ? "\(slices) gesichert":"PDF, DXF, IFC4") { plan = true }
            tool("Ausrichten","move.3d",project.groundAligned==true ? "Boden auf Z = 0":"Boden, Wand, Standfläche") { alignment=true }
            tool("Zuschneiden","crop","Box, Ebene, Kugel, Pinsel") {clipping=true}
            tool("Transformieren","move.3d","Position, Drehung, Größe") {placing=true}
            tool("Punkte bearbeiten","eraser","Freistellen und filtern") { cleanup = true }
            tool("3D-Druck","printer","3MF, STL und Sockel") { configureModel(forPrint:true) }
            if project.usedFrameCount>0 {
                tool("Motiv freistellen","person.crop.rectangle","Im Bild antippen") { isolating=true }
            }
            tool("Filmstudio","film","Drehung, Panorama, Pfad") { filmSheet=true }
            tool("Scans verbinden","square.on.square","Gemeinsame Marken") { register = true }
            tool("Maßstab prüfen","scope",String(format:"Faktor %.4f",project.scaleFromSensor ?? 1)) { reference = true }
            tool("Fläche prüfen","square.grid.3x3","Gefälle und Lot") { checkingSurface = true }
            tool("Gaussian Splatting","sparkles","3D-Ansicht und PLY") { splats = true }
        }
    }

    private var sceneCard:some View {
        // A single, full-size scene. Draw the controls over the geometry so
        // changes of tools or processing stage never recreate the camera.
        Viewer(points:visible,bounds:project.crop,model:displayed,
               measurement:$measurement,voxel:project.voxelSize ?? 0.01,
               style:showQuality ? .coverage:.original,fitView:true,hideBacks:hideBacks,frameRequest:reframe,immersive:true)
            .id(revision)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .ignoresSafeArea()
            .accessibilityIdentifier("model.canvas")
    }
    private func roundButton(_ symbol:String,_ label:String,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Image(systemName:symbol).font(.body.weight(.medium))
                .frame(width:44,height:44).background(.black.opacity(0.65),in:Circle())
        }.foregroundStyle(.white).accessibilityLabel(label)
    }
    private var topControls:some View {
        HStack(spacing:8) {
            if !focus {
                displayMode
                Spacer()
                roundButton("clock.arrow.circlepath","Verlauf") {history=true}
                    .accessibilityIdentifier("model.history")
                roundButton("arkit","USDZ in AR ansehen") {export(.ar)}
            } else {Spacer()}
            roundButton(focus ? "arrow.down.right.and.arrow.up.left":"arrow.up.left.and.arrow.down.right",
                        focus ? "Bedienelemente einblenden":"Modell ohne Bedienelemente") {
                focus.toggle()
            }
        }
    }
    private var statusHint:some View {
        Group {
            if !note.isEmpty {
                Text(note).font(.footnote.weight(.medium)).foregroundStyle(.orange).lineLimit(3)
            } else if measurement != "Zwei Punkte für den Abstand antippen" {
                Text(measurement).font(.footnote.monospacedDigit()).foregroundStyle(Color.accentColor)
            } else if showQuality && !viewingMesh {
                CoverageKey()
            } else {
                if let displayed {
                    let step=String(format:"%.1f",displayed.pitch*1000)
                        .replacingOccurrences(of:".0",with:"").replacingOccurrences(of:".",with:",")
                    let state=displayed.photoCount>0 ? "Fototextur":project.meshRecipe==nil ? "Vorschau":"Oberfläche"
                    Text("\(state) · \(step) mm").font(.caption.monospacedDigit().weight(.medium))
                } else {
                    Text("\(visible.count.formatted()) Punkte").font(.caption.monospacedDigit().weight(.medium))
                }
            }
        }.multilineTextAlignment(.center).padding(.horizontal,12).padding(.vertical,6)
            .background(.black.opacity(0.64),in:Capsule()).allowsHitTesting(false)
    }

    private func actionTile(_ title:String,_ symbol:String,highlight:Bool=false) -> some View {
        VStack(spacing:4) {
            Image(systemName:symbol).font(.system(size:18,weight:.medium)).frame(height:21)
        }.frame(maxWidth:.infinity,minHeight:48).accessibilityElement(children:.ignore).accessibilityLabel(title)
            .foregroundStyle(Color.white)
            .background(highlight ? palette.fill:Color(white:0.14).opacity(0.93),in:RoundedRectangle(cornerRadius:17))
            .contentShape(Rectangle())
    }
    private var primaryActions:some View {
        HStack(spacing:7) {
            Button {showTools.toggle()} label:{
                actionTile(showTools ? "Zurück":"Werkzeuge",showTools ? "chevron.down":"slider.horizontal.3")
            }
            Button {surveying=true} label:{actionTile("Messen","ruler")}
            if (project.frameCount ?? 0)>0 {
                Button {pictures=true} label:{actionTile("Bilder","photo.on.rectangle")}
            } else {
                Button {alignment=true} label:{actionTile("Ausrichten","move.3d")}
            }
            exportMenu
        }.buttonStyle(.plain)
    }

    private var details:some View {
        ScrollView {
            VStack(spacing:14) {
                if viewingMesh, let surface { meshInfo(surface) }
                if !visible.isEmpty { toolbox }
                else if !loading && !points.isEmpty {
                    Label("Keine Punkte im Ausschnitt",systemImage:"crop").foregroundStyle(.orange)
                    Button("Originalpunkte") {
                        if let raw=project.versions?.first {restoreVersion(raw.id)}
                    }.buttonStyle(.bordered)
                }
                if visible.count != project.count && !points.isEmpty {
                    Text("\(visible.count.formatted()) von \(project.count.formatted()) Punkten")
                        .font(.subheadline.monospacedDigit())
                }
                if project.fixedStation == true {
                    Label("Standscan · fester Kameraursprung",systemImage:"arrow.triangle.2.circlepath.camera")
                        .font(.footnote).foregroundStyle(Color.accentColor)
                }
                if let corrected=project.correctedFrames,let retired=project.retiredPoints {
                    DisclosureGroup("Scanqualität") {
                        VStack(spacing:6) {
                            if let range=project.maxRange {LabeledContent("Reichweite",value:range.scanDistance)}
                            if let pitch=project.voxelSize {
                                LabeledContent("Punktabstand",value:String(Int((pitch*1000).rounded()))+" mm")
                            }
                            if let origin=project.scanAxes?.origin {
                                if project.groundAligned==true {LabeledContent("Boden",value:"Z = 0 m")}
                                if project.wallAligned==true {LabeledContent("Drehung",value:"Wandachse")}
                                LabeledContent("Kamera bei Scanstart",value:String(format:"Z = %.3f m",origin.y))
                            }
                            LabeledContent("Korrigierte Kamerapositionen",value:corrected.formatted())
                            LabeledContent("Entfernte Fehlpunkte",value:retired.formatted())
                        }.font(.footnote.monospacedDigit())
                    }
                }
                if let original = project.requestedVoxel, let actual = project.voxelSize {
                    Text("Raumraster von \(Int((original*1000).rounded())) auf \(Int((actual*1000).rounded())) mm angepasst")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let count = project.frameCount, count > 0 {
                    Button { pictures = true } label: {
                        HStack(spacing:12) {
                            PhotoView(url:project.frame(1).photo).scaledToFill().frame(width:44,height:54)
                                .clipShape(RoundedRectangle(cornerRadius:8))
                            VStack(alignment:.leading,spacing:4) {
                                Text("\(count) Einzelbilder").font(.subheadline.bold()).foregroundStyle(.primary)
                                Text("Ansehen, neu berechnen oder teilen")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName:"chevron.right").font(.footnote)
                        }.padding(12).background(.white.opacity(0.07),in:RoundedRectangle(cornerRadius:16))
                    }.buttonStyle(.plain)
                }
                if let labels = project.labels, !labels.isEmpty {
                    Label(labels.joined(separator:" · "),systemImage:"tag").font(.footnote).foregroundStyle(Color.accentColor)
                }
                if storage.working { ProgressView("Sicherung läuft …").font(.footnote) }
                else if !storage.status.isEmpty { Text(storage.status).font(.caption).foregroundStyle(.secondary) }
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
            }.padding(4)
        }.scrollIndicators(.visible)
    }
    private var progressStrip:some View {
        HStack(spacing:12) {
            if movieProgress==nil {ProgressView().tint(Color.accentColor)}
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    Text(queuedModel ? "Starte 3D-Berechnung …":activity).font(.subheadline.weight(.medium)).lineLimit(2)
                    Spacer(minLength:4)
                    if let movieProgress {Text(movieProgress,format:.percent.precision(.fractionLength(0))).font(.caption.monospacedDigit())}
                }
                if let movieProgress {ProgressView(value:movieProgress).tint(Color.accentColor)}
            }
            if !committingModel {
                Button {queuedModel=false;operation?.cancel()} label:{Image(systemName:"xmark.circle.fill").font(.title2).frame(width:44,height:44)}
                    .accessibilityLabel("Abbrechen")
            }
        }.padding(.horizontal,13).frame(minHeight:54)
            .background(calculating || queuedModel ? palette.fill.opacity(0.94):Color(white:0.14).opacity(0.96),in:RoundedRectangle(cornerRadius:16))
    }
    private func drawer(_ height:CGFloat) -> some View {
        VStack(spacing:0) {
            HStack {
                Text("Werkzeuge").font(.headline)
                Spacer()
                Button {showTools=false} label:{
                    Image(systemName:"xmark.circle.fill").font(.title2).frame(width:44,height:44)
                }.accessibilityLabel("Werkzeuge schließen")
            }.padding(.leading,8)
            details.disabled(busy || storage.working)
        }.padding(.horizontal,8).frame(height:min(540,height*0.60))
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:21))
            #if targetEnvironment(simulator) && DEBUG
            .onAppear {
                if Fixture.mode=="toolDrawer" {Fixture.report("Full size scene · drawer presented")}
            }
            #endif
    }
    private func controls(_ height:CGFloat) -> some View {
        let ready = !busy && !showTools && !focus
        let preview = busy && makingPreview && !queuedModel
        return VStack(spacing:8) {
            if !busy && !showTools {topControls}
            Spacer(minLength:0)
            if ready {statusHint}
            // Keep the same button and accessibility target while the
            // preview finishes. Replacing the whole row can lose a tap.
            if ready || preview {modelButton}
            if busy {
                progressStrip
            } else if showTools {
                drawer(height)
            } else if ready {
                primaryActions
            }
        }.padding(.horizontal,12).padding(.vertical,7)
    }
    private var canvas:some View {
        GeometryReader { geo in
            ZStack {
                if loading {
                    ProgressView("Projekt öffnen …")
                } else if visible.isEmpty {
                    if points.isEmpty {
                        ContentUnavailableView("Keine Punkte",systemImage:"cube.transparent")
                    } else {details}
                } else {
                    sceneCard
                    if showTools && !busy {
                        Color.black.opacity(0.08).ignoresSafeArea().contentShape(Rectangle())
                            .onTapGesture {showTools=false}
                    }
                    controls(geo.size.height)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }.background(Color(white:0.06).ignoresSafeArea())
    }

    var body: some View {
        canvas.navigationTitle(project.name).navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden,for:.navigationBar)
        .toolbar(focus || calculating || queuedModel ? .hidden:.visible,for:.navigationBar)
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
                    storage.backupIfEnabled(project)
                } catch { note = error.localizedDescription }
            }
        }
        .onDisappear {queuedModel=false;operation?.cancel()}
        .task(id:project.id) {
            // Returning from full-screen measurement or Quick Look must
            // preserve the current surface, crop, camera and view mode.
            guard loadedID != project.id else { return }
            let input = project
            let replay=replayQuality
            replayQuality=nil
            solidPlan=nil
            let isNew=buildMesh
            buildMesh=false
            showTools=false
            focus=false
            queuedModel=false
            intermediate=nil
            loading = true
            visible = []
            points = []
            surface = nil
            viewingMesh = false
            retained = false
            loadedID = nil
            do {
                let loaded = try await Task.detached(priority:.userInitiated) {
                    let points = try input.displayPoints()
                    let mesh=input.currentVersion?.stage == .points ? nil:ScanModel.restore(input,points:points)
                    return (points,mesh)
                }.value
                guard !Task.isCancelled, input.id == project.id else { return }
                points = loaded.0
                update()
                loadedID = input.id
                let prior=loaded.1
                project.prepareVersions(pitch:prior?.pitch,faces:prior?.triangles,photos:prior?.photoCount,
                                        coverage:prior?.photoCoverage,fused:(prior?.fusedViews ?? 0)>0)
                quality=replay ?? suggestedQuality(project)
                if let saved = prior {
                    surface = saved
                    retained = true
                    viewingMesh = true
                }
                if project.currentVersion?.stage != .points && !visible.isEmpty && surface==nil {
                    export(.preview)
                    #if targetEnvironment(simulator) && DEBUG
                    if ["fullModel","quickResult","focus","timeline","restoreStep"].contains(Fixture.mode ?? "") {calculateModel()}
                    #endif
                    if replay != nil || (isNew && finishAfterStop && input.meshRecipe==nil) {calculateModel()}
                }
            } catch { note = error.localizedDescription }
            loading = false
        }
        .quickLookPreview($arURL)
        .sheet(isPresented:$drive) { DriveSheet(storage:storage,project:project) }
        .sheet(isPresented:$history,onDismiss:{
            if let record=replayPrint {
                replayPrint=nil
                openPrint(record.settings,crop:record.crop,palette:record.palette)
            }
        }) {
            VersionShelf(project:project,quality:quality,select:restoreVersion,open:{ item in
                showTools=false
                project=item
            },rebuild:replayOriginals,selectPrint:{replayPrint=$0})
        }
        .fullScreenCover(isPresented:$checkingSurface) {
            DeviationStudio(project:project,points:visible)
        }
        .fullScreenCover(isPresented:$surveying) {
            SurveyStudio(project:$project,points:visible,model:viewingMesh ? surface:nil).environmentObject(storage)
        }
        .fullScreenCover(isPresented:$splats) {
            SplatStudio(points:visible,project:project)
        }
        .fullScreenCover(isPresented:$plan) {
            PlanStudio(project:$project,points:visible).environmentObject(storage)
        }
        .fullScreenCover(isPresented:$register) {
            RegisterStudio(project:$project,points:visible).environmentObject(storage)
        }
        .fullScreenCover(isPresented:$alignment) {
            OrientationStudio(project:$project,points:visible) { buildMesh=true }
                .environmentObject(storage)
        }
        .fullScreenCover(isPresented:$placing) {
            PlacementStudio(project:$project,points:visible,model:viewingMesh ? surface:nil,didSave:{buildMesh=true})
                .environmentObject(storage)
        }
        .fullScreenCover(isPresented:$processing) {
            ModelStudio(project:$project,points:visible,source:surface,onApply:{model,kept in
                surface=model
                quality=suggestedQuality(project)
                retained=kept
                viewingMesh=true
                showTools=false
                note=kept ? "":"Bearbeitung gesichert · Modell wird bei Bedarf neu berechnet"
            }).environmentObject(storage)
        }
        .fullScreenCover(isPresented:$clipping) {
            ClipStudio(project:$project,points:visible,didSave:{buildMesh=true}).environmentObject(storage)
        }
        .fullScreenCover(isPresented:$cleanup) {
            CleanupStudio(project:$project,points:visible).environmentObject(storage)
        }
        .sheet(isPresented:$reference) {
            ReferenceSheet(project:$project,points:points,visible:visible).environmentObject(storage)
        }
        .sheet(isPresented:$pictures) {
            Gallery(project:$project).environmentObject(storage)
        }
        .fullScreenCover(isPresented:$isolating) {
            CutoutStudio(project:$project,points:visible).environmentObject(storage)
        }
        .fullScreenCover(isPresented:$filmSheet) {
            FilmStudio(project:$project,points:visible,surface:surface).environmentObject(storage)
        }
        .sheet(item:$calculationOptions,onDismiss:{
            if startAfterOptions {startAfterOptions=false;calculateModel()}
        }) { request in
            CalculationOptions(quality:request.quality,photos:request.photos,hasPhotos:request.hasPhotos,
                               originalHeight:request.height,current:request.plan,points:visible,
                               spacing:project.voxelSize ?? 0.01) { level,paint,plan,run in
                quality=level
                autoPhotoTexture=paint
                solidPlan=plan
                startAfterOptions=run
            }
        }
        .fullScreenCover(item:$printJob) { job in
            PrintStudio(job:job,voxel:project.voxelSize ?? 0.01,onBuilt:savePrint)
        }
        .confirmationDialog("Als .raumscan teilen",isPresented:$shareProject,titleVisibility:.visible) {
            Button("Nur sichtbare Punkte und Farben") {export(.pointsOnly)}
            Button("Vollständiges Projekt") {export(.archive)}
        } message:{
            Text("Das vollständige Projekt enthält auch Punkte außerhalb des Zuschnitts, alle Originalbilder, Tiefen, Messungen und gespeicherte Standortdaten. Die Punktkopie enthält nur den sichtbaren Ausschnitt in den Projektkoordinaten.")
        }
        .sheet(item:$file,onDismiss:{
            if let transientArchive {try? FileManager.default.removeItem(at:transientArchive)}
            transientArchive=nil
        }) { Share(url:$0.url) }
    }
}
