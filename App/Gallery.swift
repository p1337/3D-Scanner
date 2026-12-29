import SwiftUI

struct Gallery: View {
    @Binding var project: Project
    @EnvironmentObject private var storage: Storage
    @Environment(\.dismiss) private var dismiss
    @State private var files = [FrameItem]()
    @State private var settings = RebuildSettings()
    @State private var share: SharedFile?
    @State private var note: String?
    @State private var operation: Task<Void,Never>?
    @State private var progress = 0.0
    @State private var activity = ""
    @State private var redacting = false
    @State private var mode = 0
    @State private var previous: Set<Int>?
    @State private var selectionNote = ""
    private enum Suggestion { case similar, manual, color }
    private var selected: Int { files.count-settings.skip.count }
    private var busy: Bool { operation != nil }

    private func remember(_ labels: [String]) {
        var changed = project
        changed.labels = Array(Set(labels+(project.labels ?? []))).sorted()
        do {
            try changed.save()
            project = changed
            if storage.automatic { storage.backup(changed) }
        } catch { note = error.localizedDescription }
    }

    private func process(rebuild: Bool,depth: Bool = false,metric:Bool=false) {
        guard !busy, selected>0 else { return }
        let source = project, options = settings
        activity = rebuild ? "Punktwolke neu berechnen" : "Bildpaket zusammenstellen"
        progress = 0
        operation = Task { @MainActor in
            defer { operation = nil }
            let update: (Double) -> Void = { value in
                Task { @MainActor in if busy { progress = value } }
            }
            do {
                if rebuild {
                    let child = Task.detached(priority:.userInitiated) { try source.rebuild(options,progress:update) }
                    let new = try await withTaskCancellationHandler(operation:{ try await child.value },onCancel:{ child.cancel() })
                    project = new
                    if storage.automatic { storage.backup(new) }
                    dismiss()
                } else {
                    let child = Task.detached(priority:.userInitiated) {
                        let url = try exportURL("zip")
                        if metric {try source.exportRGBD(to:url,skipping:options.skip,progress:update)}
                        else {try source.exportImages(to:url,withDepth:depth,skipping:options.skip,progress:update)}
                        return url
                    }
                    let url = try await withTaskCancellationHandler(operation:{ try await child.value },onCancel:{ child.cancel() })
                    try Task.checkCancellation()
                    share = SharedFile(url:url)
                }
            } catch is CancellationError {} catch { note = error.localizedDescription }
        }
    }

    private func select(_ suggestion: Suggestion) {
        guard !busy else { return }
        let source = project,items = files,prior = settings.skip
        activity = "Kamerapositionen vergleichen"
        progress = 0
        operation = Task { @MainActor in
            defer { operation = nil }
            let update: (Double) -> Void = { value in
                Task { @MainActor in if busy { progress = value } }
            }
            do {
                let child = Task.detached(priority:.userInitiated) { () -> Set<Int> in
                    let rows = try source.frameChoices(items,progress:update)
                    let selected: [FrameChoice]
                    switch suggestion {
                    case .manual: selected = rows.filter(\.manual)
                    case .color: selected = rows.filter(\.color)
                    case .similar:
                        let subset = rows.filter { !prior.contains($0.item.id) }
                        let distinct = FrameChoice.distinct(subset,threshold:source.radius == nil ? 0.045:0.018)
                        // A single stationary view cannot support multi-frame fusion.
                        if distinct.count==1 && subset.count>1 {
                            selected = [distinct[0],subset.first { $0.item.id != distinct[0].item.id }!]
                        } else { selected = distinct }
                    }
                    return Set(selected.map { $0.item.id })
                }
                let keep = try await withTaskCancellationHandler(operation:{ try await child.value },onCancel:{ child.cancel() })
                try Task.checkCancellation()
                guard !keep.isEmpty else { note = "Keine passenden Aufnahmen gefunden."; return }
                let next = Set(items.map(\.id)).subtracting(keep)
                guard prior != next else { selectionNote = "Die aktuelle Auswahl passt bereits."; return }
                previous = prior
                settings.skip = next
                switch suggestion {
                case .manual: selectionNote = "Nur manuell aufgenommene Bilder gewählt."
                case .color: selectionNote = "Nur Farbaufnahmen gewählt."
                case .similar: selectionNote = "\(next.count-prior.count) ähnliche Ansichten abgewählt. Alle Dateien bleiben erhalten."
                }
            } catch is CancellationError {} catch { note = error.localizedDescription }
        }
    }

    private var selectionMenu: some View {
        Menu {
            Button("Ähnliche Ansichten reduzieren",systemImage:"rectangle.stack.badge.minus") { select(.similar) }
                .disabled(selected<3)
            Button("Manuell aufgenommen",systemImage:"camera") { select(.manual) }
            Button("Nur Farbfotos",systemImage:"photo") { select(.color) }
            Divider()
            Button("Alle wählen",systemImage:"checkmark.circle") {
                previous = settings.skip
                selectionNote = ""
                settings.skip = []
            }.disabled(settings.skip.isEmpty)
            Button("Vorige Auswahl",systemImage:"arrow.uturn.backward") {
                if let previous { settings.skip = previous }
                self.previous = nil
                selectionNote = ""
            }.disabled(previous==nil)
        } label: { Label("Auswahl",systemImage:"line.3.horizontal.decrease.circle") }
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    Text("\(selected) von \(files.count) gewählt").font(.subheadline.monospacedDigit().bold())
                    Spacer()
                    selectionMenu
                }
                if !selectionNote.isEmpty {
                    Text(selectionNote).font(.footnote).foregroundStyle(Color.accentColor)
                }
                NavigationLink {
                    PhotoSearch(project:$project,files:files.filter{!settings.skip.contains($0.id)})
                } label: {
                    Label("Fotos lokal durchsuchen",systemImage:"sparkle.magnifyingglass").frame(maxWidth:.infinity)
                }.buttonStyle(.bordered).disabled(selected==0)
                Text("Foto zum Messen und Teilen antippen. Unter „Auswahl“ lassen sich ähnliche Blickwinkel zusammenfassen. Manuelle Bilder bleiben dabei ausgewählt.")
                    .font(.footnote).foregroundStyle(.secondary)
                LazyVGrid(columns:[GridItem(.adaptive(minimum:102),spacing:6)],spacing:6) {
                    ForEach(files.indices,id:\.self) { index in
                        let item = files[index]
                        let use = !settings.skip.contains(item.id)
                        ZStack(alignment:.topTrailing) {
                            NavigationLink {
                                ImageInspector(project:$project,files:files,settings:$settings,remember:remember,index:index)
                            } label: {
                                Rectangle().fill(.quaternary).aspectRatio(0.75,contentMode:.fit)
                                    .overlay { FramePreview(frame:item).scaledToFill() }
                                    .overlay(alignment:.bottomLeading) {
                                        Text(item.name).font(.caption2.monospacedDigit())
                                            .foregroundStyle(.white).padding(5).background(.black.opacity(0.62),in:Capsule()).padding(6)
                                    }.clipShape(RoundedRectangle(cornerRadius:12)).opacity(use ? 1 : 0.48)
                            }.accessibilityLabel("Bild \(index+1)")
                            Button {
                                selectionNote = ""
                                if use { settings.skip.insert(item.id) } else { settings.skip.remove(item.id) }
                            } label: {
                                Image(systemName:use ? "checkmark.circle.fill" : "circle")
                                    .font(.title2).symbolRenderingMode(.palette)
                                    .foregroundStyle(use ? Color.accentColor : .white,Color.black.opacity(0.6))
                                    .frame(width:44,height:44)
                            }.accessibilityLabel(use ? "Abwählen" : "Auswählen")
                        }
                    }
                }
            }.padding(.horizontal,16).padding(.bottom,16)
        }
    }

    private var processing: some View {
        Form {
            Section {
                LabeledContent("Punktabstand",value:String(Int((settings.spacing*1000).rounded()))+" mm")
                Slider(value:Binding(get:{(settings.spacing*1000).rounded()},set:{settings.spacing=$0/1000}),in:3...80,step:1)
                    .accessibilityLabel("Punktabstand in Millimetern")
                Toggle("Raster bei Platzbedarf vergrößern",isOn:$settings.adaptive)
                if project.fixedStation != true && (project.cameraCuts ?? []).isEmpty {
                    Toggle("Bilder an vorhandenen Flächen ausrichten",isOn:$settings.align)
                    Text("Kleine Versätze werden nur bei gutem Tiefenabgleich korrigiert. Das Original bleibt erhalten.").font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("Nur hohe Konfidenz",isOn:$settings.highestConfidence)
                Toggle("Tiefensprünge filtern",isOn:$settings.cleanEdges)
                if project.radius != nil { Toggle("Gespeicherte Objektmaske",isOn:$settings.objectMask) }
                Toggle("Aktuellen Zuschnitt anwenden",isOn:$settings.useCrop)
            } header: { Text("Aus \(selected) Tiefenbildern") } footer: {
                Text("Hohe Konfidenz filtert unsichere Messungen von ARKit. Direkte LiDAR-Aufnahmen liefern keine Konfidenzwerte und bleiben erhalten. Der Kantenfilter kann feine Strukturen entfernen.")
            }
            Section {
                Button("Als neues Projekt berechnen",systemImage:"cube.transparent") { process(rebuild:true) }
                    .disabled(selected==0)
            } footer: {
                if project.cleanedGeometry==true {
                    Text("Manuell entfernte Punkte können beim Neuberechnen aus den Einzelbildern wieder erscheinen.").foregroundStyle(.orange)
                }
                Text("Ausgewählte Tiefenbilder werden mit ihren ursprünglichen Kamerapositionen zusammengeführt. Das Ergebnis kann weniger Punkte als der Live-Scan enthalten. Das Original und alle Einzelbilder bleiben erhalten.")
            }
        }
    }
    private var exports: some View {
        Form {
            Section {
                Button("Einzelbilder als ZIP",systemImage:"photo.stack") { process(rebuild:false) }
                Button("Bilder, Tiefen und Kameras",systemImage:"archivebox") { process(rebuild:false,depth:true) }
            } header: { Text("\(selected) Aufnahmen") } footer: {
                Text("Das vollständige Paket enthält RGB-D-Raster, Kalibrierung, Kamerapositionen und bei Farbbildern eine transforms.json für Nerfstudio.")
            }.disabled(selected==0)
            Section {
                Button("16-Bit-Tiefe und RGB als PNG",systemImage:"square.3.layers.3d") {
                    process(rebuild:false,metric:true)
                }
            } header:{Text("Open3D und OpenCV")} footer:{
                Text("Pro Bild drei deckungsgleiche PNG-Dateien mit Tiefe in Millimetern, Farbe oder Graustufen und Konfidenz. Dazu Kamerapositionen und Maßstab in cameras.json. Der 3D-Zuschnitt und aktive Bildmasken werden berücksichtigt. Manuelle Radierungen verändern die Quelldaten nicht.")
            }.disabled(selected==0)
            Section {
                Button("Fotos schwärzen",systemImage:"eye.slash") { redacting = true }.disabled(selected==0)
                Text("Gesichter und Schrift erkennen, manuell abdecken und nur geprüfte Kopien teilen.")
            } header:{ Text("Für die Weitergabe") }
            Section {
                Label("Bilder sind unbeschnitten",systemImage:"eye")
                Text("Die Fotos können Personen und Hintergründe außerhalb des 3D-Zuschnitts zeigen. Der Bildexport enthält keine GPS-Daten.")
            }.font(.footnote)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing:12) {
                Picker("Bilder",selection:$mode) {
                    Text("Auswahl").tag(0)
                    Text("Berechnen").tag(1)
                    Text("Export").tag(2)
                }.pickerStyle(.segmented).padding(.horizontal)
                if files.isEmpty { ContentUnavailableView("Keine Aufnahmen",systemImage:"photo.stack") }
                else if mode == 0 { grid }
                else if mode == 1 { processing }
                else { exports }
            }.navigationTitle("Einzelbilder").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Fertig") { dismiss() } }
            .disabled(busy)
            .overlay {
                if busy {
                    VStack(spacing:16) {
                        Text(activity).font(.subheadline.bold())
                        ProgressView(value:progress).frame(width:220)
                        Button("Abbrechen",role:.cancel) { operation?.cancel() }
                    }.padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
                }
            }
            .alert("Einzelbilder",isPresented:Binding(get:{ note != nil },set:{ if !$0 { note = nil } })) {
                Button("OK") { note = nil }
            } message: { Text(note ?? "") }
            .fullScreenCover(isPresented:$redacting) {
                PrivacyStudio(files:files.filter { !settings.skip.contains($0.id) })
            }
            .sheet(item:$share) { Share(url:$0.url) }
            .task {
                guard files.isEmpty else { return }
                let snapshot = project
                do {
                    let all = try await Task.detached(priority:.userInitiated) { try snapshot.frames() }.value
                    settings.adaptive = snapshot.radius == nil
                    settings.skip = Set(snapshot.excludedFrames ?? []).intersection(all.map(\.id))
                    settings.objectMask = snapshot.useFrameMasks ?? true
                    settings.highestConfidence = snapshot.highConfidenceOnly ?? false
                    settings.cleanEdges = snapshot.filterDepthEdges ?? false
                    let pitch = snapshot.voxelSize ?? 0.01
                    settings.spacing=min(0.08,max(0.003,pitch))
                    files = all
                }
                catch { note = error.localizedDescription }
            }
        }.interactiveDismissDisabled(busy)
    }
}
