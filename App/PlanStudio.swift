import SwiftUI

struct PlanStudio: View {
    @Binding var project: Project
    let points: [Point]
    @EnvironmentObject private var storage: Storage
    @Environment(\.dismiss) private var dismiss
    @State private var room: RoomProfile?
    @State private var preparingRoom = false
    @State private var cut: CutSettings
    @State private var slice: PlanSection?
    @State private var trace = PlanTrace()
    @State private var lines = true
    @State private var snap = true
    @State private var working = false
    @State private var task: Task<Void,Never>?
    @State private var message = ""
    @State private var zoom: Double = 1
    @State private var pan = CGSize.zero
    @GestureState private var scale: CGFloat = 1
    @GestureState private var translation = CGSize.zero
    @State private var file: SharedFile?
    @State private var naming = false
    @State private var title = ""
    @State private var dirty = false
    @State private var saved = false
    @State private var confirmCancel = false
    @State private var confirmReset = false

    init(project: Binding<Project>,points: [Point]) {
        _project = project
        self.points = points
        let p = project.wrappedValue
        var initial=CutSettings(p.crop,voxel:p.voxelSize ?? 0.01)
        if p.groundAligned==true,p.crop.low.y<0.85,p.crop.high.y>1.45 {initial.level=1.15}
        _cut = State(initialValue:initial)
    }
    private var range: ClosedRange<Float> { cut.axis.range(project.crop) }
    private var widthRange: ClosedRange<Float> { 0.01...max(0.02,min(2,range.upperBound-range.lowerBound)) }
    private var ready: Bool { !working && slice?.settings == cut }
    private var canSave: Bool { (project.sections?.count ?? 0)<48 && ready }
    private var summary: String {
        if let area = trace.area {
            return String(format:"%.2f m² · Umfang %.3f m",area,trace.length).replacingOccurrences(of:".",with:",")
        }
        if trace.marks.count>=2 {
            return String(format:"Strecke %.3f m",trace.length).replacingOccurrences(of:".",with:",")
        }
        return trace.marks.isEmpty ? "Zum Messen Punkte im Plan antippen" : "Nächsten Punkt antippen"
    }

    private func home() { zoom = 1; pan = .zero }

    private func reload() {
        let input = points, options = cut
        task?.cancel()
        working = true
        message = ""
        home()
        task = Task { @MainActor in
            defer { if !Task.isCancelled { task = nil; working = false } }
            let work = Task.detached(priority:.userInitiated) { try PlanSection(input,settings:options) }
            do {
                let next = try await withTaskCancellationHandler(operation:{ try await work.value },onCancel:{ work.cancel() })
                guard !Task.isCancelled else { return }
                slice = next
            } catch {
                if !Task.isCancelled {
                    slice = nil
                    message = "Hier liegen keine Messpunkte. Verschiebe oder verbreitere den Schnitt."
                }
            }
        }
    }

    private func choose(_ location: XY, radius: Double) {
        guard ready,let slice,!trace.closed else { return }
        let mark: XY
        if snap {
            guard let p = slice.snap(location,radius:radius,edges:lines) else {
                message = "Näher an eine Kante tippen oder Einrasten ausschalten."
                return
            }
            mark = p
        } else { mark = location }
        if let first = trace.marks.first, trace.marks.count>=3, norm2(mark-first)<radius*0.5 {
            closeTrace()
        } else if trace.add(mark) {
            message = ""
            dirty = true
        } else { message = "Doppelter Punkt oder sich kreuzende Strecke." }
    }

    private func closeTrace() {
        if trace.close() { message = ""; dirty = true }
        else { message = "Wähle mindestens drei Ecken ohne sich kreuzende Linien." }
    }

    private func export(_ format: PlanDrawing.Format) {
        guard ready,let slice else { return }
        let drawing = PlanDrawing(slice:slice,trace:trace,lines:lines)
        let name = project.name
        working = true
        message = ""
        task = Task { @MainActor in
            defer { task = nil; working = false }
            do {
                let url = try await Task.detached(priority:.userInitiated) { try drawing.export(format,title:name) }.value
                if !Task.isCancelled { file = SharedFile(url:url) }
            } catch { message = error.localizedDescription }
        }
    }
    private func commit(_ records: [SectionRecord]) {
        var next = project
        next.sections = records
        do {
            try next.save()
            project = next
            if storage.automatic { storage.backup(next) }
            message = "Schnitte gesichert"
            dirty = false
        } catch { message = error.localizedDescription }
    }
    private func save() {
        guard canSave else { return }
        let input = title.trimmingCharacters(in:.whitespacesAndNewlines)
        let record = SectionRecord(name:input.isEmpty ? cut.axis.rawValue:String(input.prefix(60)),
                     axis:cut.axis.axisName,level:cut.level,width:cut.width,minLength:cut.minLength,
                     marks:trace.marks,closed:trace.closed,lines:lines,room:room)
        guard record.valid else { message = "Schnitt prüfen"; return }
        commit([record]+(project.sections ?? []))
    }
    private func restore(_ item: SectionRecord) {
        guard let axis = CutAxis.allCases.first(where:{ $0.axisName==item.axis }) else { return }
        let range = axis.range(project.crop)
        guard range.contains(item.level) else { message = "Dieser Schnitt liegt außerhalb des aktuellen Zuschnitts."; return }
        var values = CutSettings(project.crop,voxel:project.voxelSize ?? 0.01,axis:axis)
        values.level = item.level
        values.width = max(0.01,min(max(0.02,min(2,range.upperBound-range.lowerBound)),item.width))
        values.minLength = min(50,max(0.02,item.minLength))
        cut = values
        trace = PlanTrace(marks:item.marks,closed:item.closed)
        room = item.room
        lines = item.lines
        dirty = false
        reload()
    }
    private func scaleLimit(_ amount: Double) -> Double { min(40,max(1,amount)) }

    private func drawing(_ slice: PlanSection) -> some View {
        let content = PlanDrawing(slice:slice,trace:trace,lines:lines)
        return GeometryReader { geo in
            let rect = CGRect(origin:.zero,size:geo.size)
            let offset = CGSize(width:pan.width+translation.width,height:pan.height+translation.height)
            let layout = PlanLayout(slice.bounds,rect:rect.insetBy(dx:27,dy:43),zoom:scaleLimit(zoom*Double(scale)),shift:offset)
            Canvas { context,_ in
                context.withCGContext { c in content.draw(c,rect:rect,layout:layout,paper:false) }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { value in
                choose(layout.metric(value.location),radius:21/layout.scale)
            })
            .simultaneousGesture(MagnificationGesture().updating($scale) { value,state,_ in
                state = value
            }.onEnded { value in zoom = scaleLimit(zoom*Double(value)) })
            .simultaneousGesture(DragGesture(minimumDistance:6).updating($translation) { value,state,_ in
                state = value.translation
            }.onEnded { value in
                pan.width += value.translation.width
                pan.height += value.translation.height
            })
        }
    }

    private var canvas: some View {
        ZStack {
            Color.white.opacity(0.055)
            if let slice { drawing(slice) }
            if working { ProgressView().padding(20).background(.regularMaterial,in:Circle()) }
            if !message.isEmpty {
                Text(message).multilineTextAlignment(.center).font(.footnote.weight(.medium))
                    .padding(10).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:14))
                    .padding(14).allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius:18))
        .overlay(alignment:.topTrailing) {
            Button("Einpassen",systemImage:"arrow.down.right.and.arrow.up.left",action:home)
                .labelStyle(.iconOnly).buttonStyle(.bordered).padding(7)
        }
        .overlay(alignment:.topLeading) {
            if let slice {
                Text("\(slice.observations.formatted()) Punkte"+(lines ? " · \(slice.lines.count) Kanten":""))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.horizontal,12).padding(.vertical,14).allowsHitTesting(false)
            }
        }
        .accessibilityLabel("Schnitt in \(cut.axis.labels), \(summary)")
    }

    private var measuring: some View {
        VStack(spacing:9) {
            Text(summary).font(.subheadline.monospacedDigit().weight(.medium)).foregroundStyle(.mint)
            HStack {
                Button("Zurück",systemImage:"arrow.uturn.backward") {
                    trace.undo(); room = nil; dirty = !trace.marks.isEmpty; message = ""
                }.labelStyle(.iconOnly).disabled(trace.marks.isEmpty)
                Button("Fläche schließen",systemImage:"pentagon") { closeTrace() }
                    .disabled(trace.closed || trace.marks.count<3)
                Button("Leeren",systemImage:"trash") { confirmReset = true }
                    .labelStyle(.iconOnly).disabled(trace.marks.isEmpty)
            }.buttonStyle(.bordered).font(.subheadline)
            HStack(spacing:18) {
                Toggle("Kanten",isOn:$lines)
                Toggle("Einrasten",isOn:$snap)
            }.font(.subheadline)
        }
    }

    private var sliders: some View {
        VStack(spacing:5) {
            if range.upperBound>range.lowerBound {
                HStack {
                    Text(cut.axis == .level ? project.groundAligned==true ? "Höhe über Boden":"Höhe ab Ursprung":"Position ab Ursprung")
                    Spacer()
                    Text(String(format:"%@  %+.3f m",cut.axis.axisName,cut.level).replacingOccurrences(of:".",with:","))
                        .monospacedDigit()
                }
                Slider(value:$cut.level,in:range,onEditingChanged:{ if !$0 { reload() } })
            }
            HStack {
                Text("Schnittbreite")
                Spacer()
                Text("\(Int((cut.width*1000).rounded())) mm").monospacedDigit()
            }
            Slider(value:$cut.width,in:widthRange,onEditingChanged:{ if !$0 { reload() } })
        }.font(.subheadline)
    }

    private var exportMenu: some View {
        Menu {
            Button("A4 mit Maßstab · PDF",systemImage:"doc.richtext") { export(.pdf) }
            Button("Plan als Bild · PNG",systemImage:"photo") { export(.png) }
            Section("CAD · Meter") {
                if cut.axis == .level {
                    Button("IFC4 · Raummodell",systemImage:"building.2") { preparingRoom = true }
                        .disabled(!trace.closed)
                }
                Button("DXF · flach auf Z = 0") { export(.flat) }
                Button("DXF · im 3D-Projekt") { export(.world) }
            }
        } label: { Label("Exportieren",systemImage:"square.and.arrow.up") }.disabled(!ready)
    }

    private var savedList: some View {
        NavigationStack {
            List {
                ForEach(project.sections ?? []) { record in
                    Button {
                        saved = false
                        restore(record)
                    } label: {
                        VStack(alignment:.leading,spacing:4) {
                            Text(record.name).font(.headline)
                            Text(String(format:"%@  %+.3f m · %d Marken",record.axis,record.level,record.marks.count))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button("Löschen",role:.destructive) {
                            commit((project.sections ?? []).filter { $0.id != record.id })
                        }
                    }
                }
            }
            .navigationTitle("Schnitte").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Fertig") { saved = false } }
        }.presentationDetents([.medium,.large])
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                VStack(spacing:12) {
                    Picker("Ansicht",selection:Binding(get:{ cut.axis },set:{ value in
                        cut = CutSettings(project.crop,voxel:project.voxelSize ?? 0.01,axis:value)
                        reload()
                    })) {
                        ForEach(CutAxis.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).disabled(!trace.marks.isEmpty || working)
                    canvas.frame(height:max(205,min(geo.size.height*0.5,geo.size.height-353)))
                    ScrollView {
                        VStack(spacing:15) {
                            measuring
                            if trace.closed && cut.axis == .level {
                                Button(room == nil ? "Wände und Öffnungen · IFC4":"Raummodell bearbeiten · IFC4",systemImage:"building.2") {
                                    preparingRoom = true
                                }.buttonStyle(.borderedProminent).disabled(!ready)
                                if room != nil {
                                    Text("Mit „Sichern“ werden die Maße und Öffnungen im Schnitt gespeichert.")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            if trace.marks.isEmpty { sliders }
                            else { Text("Leere die Messung, um den Schnitt zu verschieben.").font(.footnote).foregroundStyle(.secondary) }
                            HStack {
                                Button("Sichern",systemImage:"bookmark") {
                                    title = cut.axis.rawValue+" "+String((project.sections?.count ?? 0)+1)
                                    naming = true
                                }.disabled(!canSave)
                                Button("Schnitte (\(project.sections?.count ?? 0))",systemImage:"tray.full") {
                                    saved = true
                                }.disabled((project.sections ?? []).isEmpty || dirty)
                            }.buttonStyle(.bordered)
                            Text("Grau zeigt Messwerte. Türkis markiert geschätzte Kanten. Prüfe Öffnungen und Maße. Mit zwei Fingern zoomen und mit einem Finger verschieben.")
                                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                        }.padding(.bottom,16)
                    }.scrollBounceBehavior(.basedOnSize)
                }.padding(.horizontal,16)
            }
            .navigationTitle("Schnitt").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("Fertig") { if dirty { confirmCancel = true } else { dismiss() } }
                }
                ToolbarItem(placement:.primaryAction) { exportMenu }
            }
            .disabled(working || storage.working)
            .sheet(item:$file) { Share(url:$0.url) }
            .sheet(isPresented:$saved) { savedList }
            .fullScreenCover(isPresented:$preparingRoom) {
                RoomStudio(project:project,points:points,trace:trace,profile:room) { value in
                    room = value
                    dirty = true
                }
            }
            .onAppear { if slice == nil && !working { reload() } }
            .onDisappear { task?.cancel() }
            .alert("Schnitt sichern",isPresented:$naming) {
                TextField("Bezeichnung",text:$title)
                Button("Abbrechen",role:.cancel) {}
                Button("Sichern",action:save)
            }
            .confirmationDialog("Ungesicherte Messung verwerfen?",isPresented:$confirmCancel,titleVisibility:.visible) {
                Button("Verwerfen",role:.destructive) { dismiss() }
            }
            .confirmationDialog("Messung leeren?",isPresented:$confirmReset,titleVisibility:.visible) {
                Button("Leeren",role:.destructive) { trace = PlanTrace(); room = nil; dirty = false; message = "" }
            }
        }.interactiveDismissDisabled(working || dirty)
    }
}
