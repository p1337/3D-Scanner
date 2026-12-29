import SwiftUI

struct PhotoSearch: View {
    @Binding var project: Project
    let files: [FrameItem]
    @EnvironmentObject private var storage: Storage
    @State private var count = 8
    @State private var reading = true
    @State private var objects = true
    @State private var output: OnDeviceSearch.Series?
    @State private var job: Task<Void,Never>?
    @State private var done = 0
    @State private var total = 0
    @State private var query = ""
    @State private var note = ""
    private var running: Bool { job != nil }

    private func scan() {
        guard !running else {return}
        let input = files,source = project,limit = count,read = reading,boxes = objects
        query = ""
        done = 0
        total = 0
        note = ""
        output = nil
        job = Task { @MainActor in
            defer {job = nil}
            let worker = Task.detached(priority:.userInitiated) {
                try OnDeviceSearch.run(input,project:source,limit:limit,reading:read,objects:boxes) { n,all in
                    Task { @MainActor in if running { done=n; total=all } }
                }
            }
            do {
                let found = try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{worker.cancel()})
                try Task.checkCancellation()
                output = found
                if found.images.isEmpty { note = "Keine eindeutigen Treffer. Probiere andere Blickwinkel." }
            } catch is CancellationError { note = "Suche abgebrochen." }
            catch { note = error.localizedDescription }
        }
    }

    private func saveTag(_ label: String) {
        do {
            var copy = project
            let tags = Array(Set((copy.labels ?? [])+[label])).sorted()
            guard tags.count<=1000 else { note = "Das Projekt enthält schon 1.000 Suchbegriffe.";return }
            copy.labels = tags
            try copy.save()
            project = copy
            if storage.automatic { storage.backup(copy) }
        } catch { note = error.localizedDescription }
    }

    private var options: some View {
        Section {
            Picker("Blickwinkel",selection:$count) {
                Text("Bis zu 8").tag(8)
                Text("Bis zu 24").tag(24)
                Text("Bis zu 64").tag(64)
            }.disabled(running)
            Toggle("Objekte im Vordergrund",isOn:$objects).disabled(running)
            Toggle("Text und Codes",isOn:$reading).disabled(running)
            if running {
                if total>0 {
                    ProgressView("Bild \(min(done+1,total)) von \(total)",value:Double(done),total:Double(total))
                } else { ProgressView("Bilder wählen …") }
                Button("Abbrechen",role:.cancel) {job?.cancel()}
            } else {
                Button(output==nil ? "Lokal suchen":"Erneut suchen",systemImage:"sparkle.magnifyingglass") { scan() }
                    .disabled(files.isEmpty || storage.working)
            }
        } header: {
            Text("\(files.count) Aufnahmen ausgewählt")
        } footer: {
            Text("Vision untersucht verschiedene Blickwinkel auf diesem iPhone. Manuelle Farbaufnahmen haben Vorrang. Suchergebnisse werden erst gespeichert, wenn du einen Begriff oder einen 3D-Punkt übernimmst.")
        }
    }

    @ViewBuilder private func searchResults(_ data: OnDeviceSearch.Series) -> some View {
        let terms = PhotoMatch.frequent(data.images)
        let filtered = data.images.filter{$0.matches(query)}
        if !data.unavailable.isEmpty || data.failed>0 {
            Section {
                if !data.unavailable.isEmpty {
                    Text("Teilweise nicht verfügbar · "+data.unavailable.sorted().joined(separator:", "))
                }
                if data.failed>0 {Text("\(data.failed) Bilder übersprungen")}
            }.font(.footnote).foregroundStyle(.secondary)
        }
        if !terms.isEmpty {
            Section {
                ForEach(Array(terms.prefix(8)),id:\.term) { item in
                    let saved = (project.labels ?? []).contains(item.term)
                    HStack {
                        Button { query = query == item.term ? "":item.term } label: {
                            HStack {
                                Text(item.term).lineLimit(2)
                                Spacer()
                                Text("\(item.count)").foregroundStyle(.secondary).monospacedDigit()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Button {saveTag(item.term)} label: {
                            Image(systemName:saved ? "checkmark.circle.fill":"plus.circle").font(.title2).frame(width:38,height:36)
                        }.buttonStyle(.borderless).disabled(saved || storage.working)
                            .accessibilityLabel("Als Suchbegriff speichern")
                    }
                }
            } header: {
                Text("Kategorien · Anzahl Fotos")
            } footer: {
                Text("Tippe auf einen Vorschlag zum Filtern. Mit + übernimmst du den Begriff in die Projektsuche. Prüfe die Ergebnisse vor dem Speichern.")
            }
        }
        if !data.images.isEmpty {
            Section {
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("Bild, Begriff oder Text",text:$query).autocorrectionDisabled().textInputAutocapitalization(.never)
                    if !query.isEmpty {
                        Button {query=""} label:{ Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain)
                            .accessibilityLabel("Filter löschen")
                    }
                }
                ForEach(filtered) { item in
                    NavigationLink {
                        FindingsView(project:$project,match:item)
                    } label: {
                        HStack(spacing:12) {
                            PhotoView(url:item.file.photo).scaledToFill().frame(width:58,height:74)
                                .clipShape(RoundedRectangle(cornerRadius:8))
                            VStack(alignment:.leading,spacing:4) {
                                Text("Bild "+item.file.name).font(.subheadline.bold())
                                Text(item.findings.prefix(4).map{$0.content}.joined(separator:" · "))
                                    .lineLimit(2).font(.caption).foregroundStyle(.secondary)
                                let n = item.findings.filter{$0.mark != nil}.count
                                if n>0 { Label("\(n) mit Tiefe",systemImage:"scope").font(.caption).foregroundStyle(Color.accentColor) }
                            }
                        }
                    }
                }
                if filtered.isEmpty { Text("Keine Treffer für diesen Filter.").foregroundStyle(.secondary) }
            } header:{ Text("\(filtered.count) Trefferbilder · \(data.examined) geprüft") }
        }
    }

    var body: some View {
        List {
            options
            if !note.isEmpty {Text(note).foregroundStyle(.orange).font(.footnote)}
            if let output {searchResults(output)}
        }.navigationTitle("Fotos durchsuchen").navigationBarTitleDisplayMode(.inline)
            .onDisappear { job?.cancel() }
    }
}

struct FindingsView: View {
    @Binding var project: Project
    let match: PhotoMatch
    @EnvironmentObject private var storage: Storage
    @State private var selection: UUID?
    @State private var title = ""
    @State private var asking = false
    @State private var info = ""
    @State private var ratio = CGFloat(0.75)
    @State private var saved = Set<UUID>()
    private var chosen: ImageFinding? {
        match.findings.first(where:{$0.id==selection}) ?? match.findings.first(where:{$0.mark != nil})
            ?? match.findings.first(where:{$0.box != nil}) ?? match.findings.first
    }
    private func persist() {
        guard let found=chosen,let point=found.mark else {return}
        let name = String(title.trimmingCharacters(in:.whitespacesAndNewlines).prefix(70))
        let new = MeasureRecord(name:name,marks:[point],closed:false)
        let previous = project.measurements ?? []
        guard new.valid else {info="Name fehlt.";return}
        guard previous.count<48 else {info="Die 48 Messungen des Projekts sind belegt.";return}
        var copy=project
        copy.measurements = previous+[new]
        do {
            try copy.save()
            project = copy
            if storage.automatic {storage.backup(copy)}
            saved.insert(found.id)
            info = "Unter „3D messen“ gespeichert."
        } catch { info=error.localizedDescription }
    }

    private var overlay: some View {
        PhotoView(url:match.file.photo,fullSize:true).aspectRatio(ratio,contentMode:.fit)
            .overlay {
                GeometryReader { geo in
                    if let region = chosen?.box {
                        let size = geo.size
                        RoundedRectangle(cornerRadius:5)
                            .stroke(Color.accentColor,lineWidth:3)
                            .shadow(color:.black.opacity(0.62),radius:2)
                            .frame(width:region.width*size.width,height:region.height*size.height)
                            .position(x:region.midX*size.width,y:region.midY*size.height)
                        if let mark = chosen?.onPhoto {
                            Circle().fill(Color.accentColor).frame(width:10,height:10)
                                .overlay(Circle().stroke(.black,lineWidth:2))
                                .position(x:CGFloat(mark.x)*size.width,y:CGFloat(mark.y)*size.height)
                        }
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius:14))
    }

    private func item(_ f: ImageFinding) -> some View {
        Button {
            selection=f.id
            info=""
        } label: {
            HStack(spacing:10) {
                Image(systemName:f.kind.symbol).frame(width:24)
                VStack(alignment:.leading,spacing:3) {
                    Text(f.content).font(.subheadline.bold()).lineLimit(2)
                    Text(f.kind.rawValue+" · "+String(Int(f.confidence*100))+" %")
                        .font(.caption).foregroundStyle(.secondary)
                }.multilineTextAlignment(.leading)
                Spacer()
                if f.mark != nil {Image(systemName:"scope").foregroundStyle(Color.accentColor)}
            }.padding(12)
                .background(chosen?.id==f.id ? Color.accentColor.opacity(0.19):Color.secondary.opacity(0.11),in:RoundedRectangle(cornerRadius:14))
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var selectedInfo: some View {
        if let result=chosen {
            Text(result.content).font(.headline).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
            if let point=result.mark {
                let xyz = Survey.zUp(point)
                Text(String(format:"X %.3f   Y %.3f   Z %.3f m",locale:Locale(identifier:"de_DE"),xyz.x,xyz.y,xyz.z))
                    .font(.footnote.monospacedDigit()).foregroundStyle(Color.accentColor)
                Button("3D-Punkt benennen",systemImage:"mappin.and.ellipse") {
                    title = result.kind == .code ? "Code im Bild "+match.file.name:String(result.content.prefix(70))
                    asking = true
                }.buttonStyle(.bordered).disabled(saved.contains(result.id) || storage.working)
                Text("Der Messpunkt liegt auf der sichtbaren Oberfläche im Rahmen. Vor der Übernahme im Bild kontrollieren.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if result.box != nil {
                Text("Keine eindeutige Tiefe für diesen Bereich.").font(.footnote).foregroundStyle(.secondary)
            }
            if !info.isEmpty {Text(info).font(.footnote).foregroundStyle(Color.accentColor)}
        }
    }
    var body: some View {
        ScrollView {
            VStack(spacing:12) {
                overlay.frame(maxHeight:398)
                selectedInfo
                ForEach(match.findings) { result in item(result) }
            }.padding()
        }.navigationTitle("Bild "+match.file.name).navigationBarTitleDisplayMode(.inline)
            .alert("Messpunkt speichern",isPresented:$asking) {
                TextField("Bezeichnung",text:$title)
                Button("Abbrechen",role:.cancel) {}
                Button("Sichern") {persist()}
            } message: {Text("Der Name wird im Projekt und in der Sicherung gespeichert.")}
            .task(id:match.id) {
                if let h=try? match.file.header() {ratio=CGFloat(h.imageWidth)/CGFloat(h.imageHeight)}
            }
    }
}
