import SwiftUI

struct SurveyStudio: View {
    @Environment(\.scanPalette) private var palette
    @Binding var project: Project
    let points: [Point]
    let model: ScanModel?
    @EnvironmentObject private var storage: Storage
    @Environment(\.dismiss) private var dismiss
    @State private var key = UUID()
    @State private var angle = ViewAngle.free
    @AppStorage("hidePointBacks") private var hideBacks=true
    @State private var style = CloudTint.original
    @State private var pointScale: Float = 1
    @State private var wireframe = false
    @State private var survey = Survey()
    @State private var hint = ""
    @State private var name = ""
    @State private var naming = false
    @State private var dirty = false
    @State private var discard = false
    @State private var listing = false
    @State private var checkingSurface = false
    @State private var measuring = true
    @State private var file: SharedFile?
    @State private var deleting: MeasureRecord?
    @State private var note = ""
    @State private var selectedID: UUID?

    init(project: Binding<Project>,points: [Point],model: ScanModel?,initial: MeasureRecord? = nil,
         angle: ViewAngle = .free,style: CloudTint = .original) {
        self._project = project
        self.points = points
        self.model = model
        self._angle = State(initialValue:angle)
        self._style = State(initialValue:style)
        if let initial {
            self._survey = State(initialValue:Survey(initial))
            self._selectedID = State(initialValue:initial.id)
        }
    }
    private var records: [MeasureRecord] { project.measurements ?? [] }
    private var pitch: Float { project.voxelSize ?? 0.01 }
    private var tolerance: Double { min(0.06,max(0.01,2*Double(pitch))) }

    private func pick(_ p: V,_ ray: V) {
        guard measuring else { return }
        guard !survey.closed else { hint = "Fläche geschlossen. Mit „Neu“ eine weitere Messung beginnen."; return }
        if survey.add(p) {
            hint = ""
            dirty = true
            UISelectionFeedbackGenerator().selectionChanged()
        } else { hint = survey.marks.count>=100 ? "Höchstens 100 Messpunkte" : "Anderen Punkt antippen" }
    }
    private func closeFace() {
        guard let candidate = survey.face else {
            hint = "Umriss überkreuzt oder zu schmal. Ecken der Reihe nach antippen."
            return
        }
        guard survey.close(tolerance:tolerance) else {
            hint = String(format:"Die Punkte liegen bis zu %.0f mm neben der Ebene. Bitte Fläche aufteilen.",candidate.peak*1000)
            return
        }
        dirty = true
        hint = ""
    }
    private func change(_ updated: [MeasureRecord]) -> Bool {
        guard updated.count<=48,updated.allSatisfy(\.valid) else {
            note = "Maximal 48 Messungen mit jeweils 100 Punkten möglich."
            return false
        }
        do {
            var output = project
            output.measurements = updated
            try output.save()
            project = output
            if storage.automatic { storage.backup(output) }
            return true
        } catch { note = error.localizedDescription; return false }
    }
    private func save() {
        let title = String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(70))
        guard !title.isEmpty else { note = "Name fehlt."; return }
        let record = MeasureRecord(name:title,marks:survey.marks,closed:survey.closed)
        if change(records+[record]) { dirty = false; selectedID = record.id; hint = "„\(title)“ gespeichert" }
    }
    private func reset() {
        survey = Survey()
        hint = ""
        dirty = false
        selectedID = nil
    }
    private func load(_ record: MeasureRecord) {
        survey = Survey(record)
        dirty = false
        selectedID = record.id
        hint = record.name
        measuring = true
        listing = false
    }

    private func share(_ entries: [MeasureRecord],dxf: Bool) {
        guard !entries.isEmpty else { return }
        do {
            let suffix = dxf ? "dxf":"csv"
            let content = dxf ? Survey.dxf(entries):Survey.csv(entries)
            let url = try exportURL(suffix).deletingLastPathComponent().appendingPathComponent("RaumScan-Messungen."+suffix)
            try content.write(to:url,options:.atomic)
            file = SharedFile(url:url)
        } catch { note = error.localizedDescription }
    }

    private var cameraMenu: some View {
        Menu {
            Picker("Blickrichtung",selection:$angle) {
                ForEach(ViewAngle.allCases,id:\.self) { Label($0.rawValue,systemImage:$0.symbol).tag($0) }
            }
            Button("Einpassen",systemImage:"arrow.up.left.and.arrow.down.right") { key = UUID() }
            if model == nil {
                Toggle("Rückseiten ausblenden",isOn:$hideBacks)
                Picker("Darstellung",selection:$style) {
                    ForEach(CloudTint.allCases.filter{$0 != .coverage || project.hasViewData==true},id:\.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Punktgröße",selection:$pointScale) {
                    Text("Fein").tag(Float(0.6))
                    Text("Normal").tag(Float(1))
                    Text("Groß").tag(Float(1.7))
                }
            } else {
                Toggle("Drahtgitter",isOn:$wireframe)
            }
        } label: {
            Label(angle.rawValue,systemImage:angle.symbol)
                .font(.subheadline.bold()).padding(.horizontal,14).frame(minHeight:43)
                .foregroundStyle(.white).background(.black.opacity(0.7),in:Capsule())
        }.onChange(of:angle) { _,_ in key = UUID() }
    }

    private var measureMenu: some View {
        Menu {
            Button("Gesicherte Messungen · \(records.count)",systemImage:"list.bullet") { listing = true }
                .disabled(records.isEmpty || dirty)
            if !survey.marks.isEmpty {
                let current = MeasureRecord(name:"Messung",marks:survey.marks,closed:survey.closed)
                Section("Aktuelle Messung") {
                    if survey.marks.count>=3 {
                        Button("Fläche über die ersten 3 Punkte prüfen",systemImage:"square.grid.3x3") { checkingSurface = true }
                    }
                    Button("CSV mit Maßen",systemImage:"tablecells") { share([current],dxf:false) }
                    Button("3D-DXF",systemImage:"square.3.layers.3d") { share([current],dxf:true) }
                }
            }
            if !records.isEmpty {
                Section("Alle gesicherten Messungen") {
                    Button("CSV mit Maßen",systemImage:"tablecells") { share(records,dxf:false) }
                    Button("3D-DXF",systemImage:"square.3.layers.3d") { share(records,dxf:true) }
                }
            }
        } label: { Label("Liste und Export",systemImage:"ellipsis.circle") }
    }

    private var canvas: some View {
        ZStack {
            Viewer(points:points,bounds:project.crop,model:model,measurement:$hint,voxel:pitch,
                   references:measuring ? survey.marks:[],onReference:pick,angle:angle,style:style,
                   pointScale:pointScale,showWireframe:wireframe,closedChain:survey.closed,fitView:true,hideBacks:hideBacks)
                .id(key)
            VStack(spacing:6) {
                HStack {
                    cameraMenu
                    Spacer()
                    Button { measuring.toggle(); hint = "" } label: {
                        Image(systemName:"ruler").font(.body.bold()).frame(width:45,height:45)
                            .foregroundStyle(Color.white)
                            .background(measuring ? palette.fill:Color.black.opacity(0.7),in:Circle())
                    }.accessibilityLabel(measuring ? "Messung ausblenden":"Messung anzeigen")
                }
                Spacer()
                if style == .elevation && model == nil {
                    HStack(spacing:8) {
                        Text(metric(Double(project.crop.low.y)))
                        LinearGradient(colors:[.indigo,.blue,.mint,.yellow,.red],startPoint:.leading,endPoint:.trailing)
                            .frame(width:110,height:6).clipShape(Capsule())
                        Text(metric(Double(project.crop.high.y)))
                    }.font(.caption.monospacedDigit()).padding(8)
                        .background(.black.opacity(0.78),in:Capsule()).allowsHitTesting(false)
                }
                if !hint.isEmpty && measuring {
                    Text(hint).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
                        .padding(9).background(.regularMaterial,in:RoundedRectangle(cornerRadius:12))
                        .allowsHitTesting(false)
                }
            }.padding(12)
        }.frame(minHeight:180,maxHeight:.infinity)
    }

    private func metric(_ value: Double) -> String {
        String(format:"%.3f m",value).replacingOccurrences(of:".",with:",")
    }
    private func area(_ value: Double) -> String {
        String(format:"%.3f m²",value).replacingOccurrences(of:".",with:",")
    }
    private func degrees(_ value: Double) -> String {
        String(format:"%.1f°",value).replacingOccurrences(of:".",with:",")
    }
    private func stat(_ label: String,_ value: String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.monospacedDigit().bold()).lineLimit(1).minimumScaleFactor(0.65)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    @ViewBuilder private var result: some View {
        if let last = survey.marks.last {
            let xyz = Survey.zUp(last)
            if survey.closed,let face = survey.face {
                HStack { stat("Fläche",area(face.area)); stat("Grundfläche",area(face.horizontal)); stat("Umfang",metric(survey.total)) }
            } else if let edge = survey.edges.last {
                HStack {
                    stat("Letzte Strecke",metric(edge.length))
                    stat("Waagerecht",metric(edge.horizontal))
                    stat("Höhendifferenz",metric(edge.vertical))
                }
                HStack {
                    stat("Länge gesamt",metric(survey.total))
                    stat("Neigung",degrees(edge.slope))
                    if let angle = survey.angle(at:survey.marks.count-2) { stat("Winkel",degrees(angle)) }
                    else { stat("Messpunkte","\(survey.marks.count)") }
                }
            }
            HStack { stat("X",metric(xyz.x)); stat("Y",metric(xyz.y)); stat("Z",metric(xyz.z)) }.foregroundStyle(Color.accentColor)
        } else {
            Text("Tippe auf Messpunkte für Position, Strecke und Winkel. Ecken einer ebenen Fläche der Reihe nach wählen.")
                .frame(maxWidth:.infinity,alignment:.leading).font(.footnote).foregroundStyle(.secondary)
            if model != nil {
                Text("Gemessen wird an den ursprünglichen Punkten hinter der Modellansicht.")
                    .frame(maxWidth:.infinity,alignment:.leading).font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var panel: some View {
        VStack(spacing:12) {
            result
            HStack(spacing:8) {
                Button("Zurücknehmen",systemImage:"arrow.uturn.backward") {
                    survey.undo(); dirty = !survey.marks.isEmpty; hint = ""
                }.labelStyle(.iconOnly).disabled(survey.marks.isEmpty)
                Button("Neu") {
                    if dirty { discard = true } else { reset() }
                }.disabled(survey.marks.isEmpty)
                Spacer()
                Button {
                    name = "Messung \(records.count+1)"
                    naming = true
                } label: { Label("Sichern",systemImage:"plus.circle") }
                    .primaryControl().disabled(survey.marks.isEmpty || !dirty || storage.working)
            }.buttonStyle(.bordered)
            if survey.marks.count>=3 && !survey.closed {
                Button("Fläche schließen",systemImage:"pentagon") { closeFace() }.font(.footnote)
            } else if !records.isEmpty && !dirty {
                Button("Messungen anzeigen · \(records.count)",systemImage:"list.bullet") { listing = true }.font(.footnote)
            }
        }.padding(.horizontal).padding(.bottom,8)
    }

    private var list: some View {
        NavigationStack {
            List {
                ForEach(records) { record in
                    Button { load(record) } label: {
                        let item = Survey(record)
                        VStack(alignment:.leading,spacing:5) {
                            Text(record.name).font(.headline)
                            HStack {
                                Text("\(record.marks.count) Punkte")
                                Text(metric(item.total))
                                if item.closed,let face = item.face { Text(area(face.area)) }
                            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }.swipeActions {
                        Button("Entfernen",role:.destructive) { deleting = record }
                    }
                }
            }.navigationTitle("Messungen")
            .toolbar { Button("Fertig") { listing = false } }
            .confirmationDialog("Messung entfernen?",isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting = nil } }),
                                titleVisibility:.visible,presenting:deleting) { entry in
                Button("Entfernen",role:.destructive) {
                    if change(records.filter { $0.id != entry.id }),selectedID==entry.id { reset() }
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing:14) {
                canvas
                if measuring { panel }
            }
            .navigationTitle(measuring ? "3D messen":project.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Fertig") { if dirty { discard = true } else { dismiss() } } }
                ToolbarItem(placement:.primaryAction) { measureMenu }
            }
        }.sheet(isPresented:$listing) { list }
        .fullScreenCover(isPresented:$checkingSurface) {
            DeviationStudio(project:project,points:points,marks:survey.marks)
        }
        .sheet(item:$file) { Share(url:$0.url) }
        .alert("Messung sichern",isPresented:$naming) {
            TextField("Bezeichnung",text:$name)
            Button("Abbrechen",role:.cancel) {}
            Button("Sichern") { save() }
        }
        .alert("Messung",isPresented:Binding(get:{ !note.isEmpty },set:{ if !$0 { note = "" } })) {
            Button("OK") { note = "" }
        } message: { Text(note) }
        .confirmationDialog("Ungesicherte Messung verwerfen?",isPresented:$discard,titleVisibility:.visible) {
            Button("Neu beginnen") { reset() }
            Button("Verwerfen und schließen",role:.destructive) { dismiss() }
        }
    }
}
