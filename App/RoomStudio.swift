import SwiftUI

struct RoomStudio: View {
    @Environment(\.dismiss) private var dismiss
    let trace: PlanTrace
    let points: [Point]
    let name: String
    let spacing: Float
    let commit: (RoomProfile)->Void
    @State private var draft: RoomProfile
    @State private var focus = 0
    @State private var page = 0
    @State private var plan = false
    @State private var suggestions = [WallOpening]()
    @State private var file: SharedFile?
    @State private var notice = ""
    @State private var work: Task<Void,Never>?
    @State private var busy = false
    @State private var leaving = false
    @State private var edited = false

    init(project: Project,points: [Point],trace: PlanTrace,profile: RoomProfile?,commit:@escaping (RoomProfile)->Void) {
        self.name = project.name
        self.points = points
        self.trace = trace
        self.spacing = project.voxelSize ?? 0.01
        self.commit = commit
        var preset=RoomShape.profile(project.crop)
        if project.groundAligned==true && project.crop.low.y<0.05 && project.crop.high.y>0 {
            preset.floor=0
            let ceiling=Double(project.crop.high.y)
            if (1.3...15).contains(ceiling) {preset.height=(ceiling*1000).rounded()/1000}
        }
        _draft = State(initialValue:profile ?? preset)
    }

    private var model: RoomShape? { try? RoomShape(trace,draft) }
    private var issue: String {
        do { _ = try RoomShape(trace,draft); return "" }
        catch { return error.localizedDescription }
    }

    private func export() {
        guard let model,!busy else { return }
        busy = true
        notice = ""
        let projectName = name
        work = Task { @MainActor in
            defer { busy = false; work = nil }
            do {
                let url = try await Task.detached(priority:.userInitiated) {
                    let path = try exportURL("ifc")
                    try model.writeIFC(to:path,name:projectName)
                    return path
                }.value
                if !Task.isCancelled { file = SharedFile(url:url) }
            } catch { notice = error.localizedDescription }
        }
    }

    private func find() {
        guard !busy,let shape = model else { return }
        let cloud = points, voxel = spacing
        busy = true
        notice = ""
        suggestions = []
        work = Task { @MainActor in
            defer { busy = false; work = nil }
            let job = Task.detached(priority:.userInitiated) {
                try OpeningFinder.find(shape,points:cloud,spacing:voxel)
            }
            do {
                let result = try await withTaskCancellationHandler(operation:{ try await job.value },onCancel:{ job.cancel() })
                guard !Task.isCancelled else { return }
                if let first = result.first {
                    focus = first.edge
                    suggestions = result
                    plan = true
                } else { notice = "Keine weiteren eindeutigen Lücken. Öffnungen lassen sich auch von Hand eintragen." }
            } catch { if !Task.isCancelled { notice = error.localizedDescription } }
        }
    }

    private func add(_ entry: WallOpening) {
        var next = draft
        next.holes.append(entry)
        guard (try? RoomShape(trace,next)) != nil else {
            notice = "Keine freie Stelle für diese Öffnung. Lage und Wand prüfen."
            return
        }
        notice = ""
        edited = true
        draft = next
        focus = entry.edge
        suggestions.removeAll { $0.id==entry.id }
    }

    private func newOpening(_ kind: WallOpening.Kind) {
        guard let shape = model, shape.sides.indices.contains(focus) else { return }
        let side = shape.sides[focus]
        let end = min(side.length,side.along(side.outerEnd))
        var previous = max(0,side.along(side.outerStart))
        var spans = [(Double,Double)]()
        for item in draft.holes.filter({$0.edge==focus}).sorted(by:{$0.start<$1.start}) {
            spans.append((previous,item.start))
            previous = item.end
        }
        spans.append((previous,end))
        guard let span = spans.max(by:{ ($0.1-$0.0)<($1.1-$1.0) }),span.1-span.0>0.15 else {
            notice = "Auf dieser Wand ist zu wenig Platz."
            return
        }
        let width = min(kind == .window ? 1.2:0.9,span.1-span.0-0.1)
        let sill = kind == .window ? min(0.9,draft.height*0.4) : 0
        let height = min(kind == .window ? 1.25:2.1,draft.height-sill-0.05)
        add(WallOpening(kind:kind,edge:focus,start:(span.0+span.1-width)/2,width:width,sill:sill,height:height))
    }

    private func layout(_ shape: RoomShape,_ size: CGSize) -> PlanLayout {
        var bounds = PlanBounds(trace.marks[0],trace.marks[0])
        for side in shape.sides { bounds.add(side.start); bounds.add(side.outerStart) }
        return PlanLayout(bounds,rect:CGRect(origin:.zero,size:size).insetBy(dx:27,dy:25))
    }

    private func diagram(_ shape: RoomShape) -> some View {
        GeometryReader { geo in
            let map = layout(shape,geo.size)
            Canvas { ctx,_ in
                for (i,s) in shape.sides.enumerated() {
                    let active = i==focus
                    var wall = Path()
                    for v in [s.start,s.end,s.outerEnd,s.outerStart] {
                        if wall.isEmpty { wall.move(to:map.project(v)) }
                        else { wall.addLine(to:map.project(v)) }
                    }
                    wall.closeSubpath()
                    ctx.fill(wall,with:.color(active ? Color.accentColor:.white.opacity(0.6)))
                    ctx.stroke(wall,with:.color(active ? Color.accentColor:.white.opacity(0.5)),lineWidth:1.75)
                    let offset = shape.parameters.thickness+11/map.scale
                    let label = map.project(s.mid+s.normal*offset)
                    ctx.draw(Text("\(i+1)").font(.caption.bold()).foregroundColor(active ? Color.accentColor:.white),at:label)
                    if active {
                        let corner = map.project(s.start)
                        ctx.fill(Path(ellipseIn:CGRect(x:corner.x-4,y:corner.y-4,width:8,height:8)),with:.color(.orange))
                    }
                }
                for v in draft.holes+suggestions {
                    guard shape.sides.indices.contains(v.edge) else { continue }
                    let side = shape.sides[v.edge]
                    let offset = side.normal*(draft.thickness*0.5)
                    let start = map.project(side.at(v.start)+offset),end = map.project(side.at(v.end)+offset)
                    var edge = Path()
                    edge.move(to:start); edge.addLine(to:end)
                    let suggestion = suggestions.contains(where:{$0.id==v.id})
                    ctx.stroke(edge,with:.color(suggestion ? .yellow:.cyan),
                               style:StrokeStyle(lineWidth:max(3,draft.thickness*map.scale),dash:suggestion ? [6,4]:[]))
                }
            }.contentShape(Rectangle()).onTapGesture { location in
                let actual = map.metric(location)
                let distances = shape.sides.map { side in
                    norm2(side.at(min(side.length,max(0,side.along(actual))))-actual)
                }
                if let best = distances.indices.min(by:{ distances[$0]<distances[$1] }) {
                    focus = best
                }
            }
        }.background(Color(red:0.045,green:0.068,blue:0.087))
    }

    @ViewBuilder private var preview: some View {
        if let model {
            ZStack(alignment:.topTrailing) {
                if plan { diagram(model) }
                else { RoomPreview(model:model,selected:focus) }
                Button {
                    plan.toggle()
                } label: {
                    Image(systemName:plan ? "cube":"square.split.2x2")
                        .frame(width:40,height:40).background(.black.opacity(0.6),in:Circle())
                }.padding(9).accessibilityLabel(plan ? "3D-Ansicht":"Draufsicht")
            }.clipShape(RoundedRectangle(cornerRadius:20))
        } else {
            Label(issue,systemImage:"exclamationmark.triangle")
                .font(.subheadline).foregroundStyle(.orange).multilineTextAlignment(.center)
                .padding().frame(maxWidth:.infinity,maxHeight:.infinity).background(.thinMaterial,in:RoundedRectangle(cornerRadius:20))
        }
    }

    private func metric(_ label: String,_ amount: Binding<Double>,signed: Bool = false) -> some View {
        HStack {
            Text(label)
            Spacer()
            if signed {
                Button { amount.wrappedValue.negate() } label: { Image(systemName:"plusminus") }
                    .buttonStyle(.borderless).accessibilityLabel("Vorzeichen wechseln")
            }
            TextField("Meter",value:amount,format:.number.grouping(.never).precision(.fractionLength(0...3)))
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                .frame(width:96).foregroundStyle(Color.accentColor)
            Text("m").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var setup: some View {
        Section {
            metric("Boden ab Ursprung",$draft.floor,signed:true)
            metric("Lichte Höhe",$draft.height)
            if draft.includeWalls { metric("Wandstärke",$draft.thickness) }
        } header: { Text("Maße prüfen") } footer: {
            Text("Boden und Höhe sind Startwerte aus dem Ausschnitt. Die angenommene Wandstärke verläuft nach außen. Kontrolliere alle drei Maße vor dem Export.")
        }
        Section {
            Toggle("Wände",isOn:$draft.includeWalls)
                .disabled(!draft.includeSpace)
            Toggle("Raumvolumen",isOn:$draft.includeSpace)
                .disabled(!draft.includeWalls)
        } footer: {
            Text("IFC4 enthält den Raumkörper mit Flächen und Volumen sowie die gewählten Wände und Öffnungen. Der Scanursprung bleibt erhalten.")
        }
    }

    private func proposed(_ item: WallOpening) -> some View {
        HStack {
            Button { focus = item.edge; plan = true } label: {
                VStack(alignment:.leading,spacing:4) {
                    Text("\(item.kind.rawValue) · Wand \(item.edge+1)").foregroundStyle(.yellow)
                    Text(String(format:"%.2f × %.2f m",item.width,item.height))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }.buttonStyle(.borderless)
            Spacer()
            Button { add(item) } label: { Image(systemName:"checkmark.circle.fill").font(.title2) }
                .buttonStyle(.borderless).accessibilityLabel("Vorschlag übernehmen")
            Button { suggestions.removeAll { $0.id==item.id } } label: { Image(systemName:"xmark.circle").font(.title2) }
                .buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel("Vorschlag verwerfen")
        }
    }

    private func edit(_ hole: Binding<WallOpening>) -> some View {
        Section {
            Picker("Typ",selection:hole.kind) {
                ForEach(WallOpening.Kind.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            metric("Ab Wandanfang",hole.start)
            metric("Breite",hole.width)
            metric("Ab Boden",hole.sill)
            metric("Höhe",hole.height)
            Button("Entfernen",role:.destructive) {
                let id = hole.wrappedValue.id
                draft.holes.removeAll { $0.id==id }
            }
        } header: { Text("\(hole.wrappedValue.kind.rawValue) · Wand \(focus+1)") }
    }

    @ViewBuilder private var openings: some View {
        if !draft.includeWalls {
            Section { Toggle("Wände einbeziehen",isOn:$draft.includeWalls) }
        } else {
            Section {
                Button("Öffnungen suchen",systemImage:"viewfinder") { find() }
                    .disabled(busy || model == nil || draft.holes.count>=24)
                ForEach(suggestions) { item in proposed(item) }
            } footer: {
                Text("Gelb gestrichelt sind Vorschläge. Eine Lücke kann auch durch Glas oder eine verdeckte Wand entstehen. Erst mit dem Haken wird sie übernommen.")
            }
            Section {
                Picker("Wand",selection:$focus) {
                    ForEach(Array(trace.edges.indices),id:\.self) { i in
                        let edge = trace.edges[i]
                        Text(String(format:"%d · %.2f m",i+1,norm2(edge.1-edge.0))).tag(i)
                    }
                }
                Menu {
                    ForEach(WallOpening.Kind.allCases,id:\.self) { option in
                        Button(option.rawValue) { newOpening(option) }
                    }
                } label: { Label("Öffnung eintragen",systemImage:"plus.circle") }
                    .disabled(model == nil || draft.holes.count>=24)
            } footer: {
                Text("Tippe im Grundriss auf eine Wand. Der orange Punkt markiert ihren Anfang. Zum Prüfen in 3D auf den Würfel tippen.")
            }
            ForEach($draft.holes) { hole in
                if hole.wrappedValue.edge==focus { edit(hole) }
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing:10) {
                preview.frame(height:235).padding(.horizontal)
                if let model {
                    Text(String(format:"%.2f m² · %.2f m³ · %d Öffnungen",model.area,model.volume,draft.includeWalls ? draft.holes.count:0))
                        .font(.subheadline.monospacedDigit()).foregroundStyle(Color.accentColor)
                }
                Picker("Bearbeiten",selection:$page) {
                    Text("Raum").tag(0)
                    Text("Öffnungen").tag(1)
                }.pickerStyle(.segmented).padding(.horizontal)
                if !notice.isEmpty {
                    Text(notice).font(.footnote).foregroundStyle(.orange).padding(.horizontal)
                }
                Form {
                    if page==0 { setup } else { openings }
                }.scrollDismissesKeyboard(.immediately)
                Button { export() } label: {
                    Label("IFC4 exportieren",systemImage:"square.and.arrow.up").frame(maxWidth:.infinity)
                }.primaryControl().controlSize(.large).padding(.horizontal).disabled(model==nil)
            }.padding(.bottom,8)
            .navigationTitle("Raummodell").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("Zurück") { if edited { leaving = true } else { dismiss() } }
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Übernehmen") { commit(draft); dismiss() }.disabled(model==nil)
                }
                ToolbarItemGroup(placement:.keyboard) {
                    Spacer()
                    Button("Fertig") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil) }
                }
            }
            .disabled(busy)
            .overlay {
                if busy { ProgressView().padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:20)) }
            }
            .onChange(of:page) { _,next in if next==1 { plan = true } }
            .onChange(of:draft) { old,new in
                edited = true
                if old.floor != new.floor || old.height != new.height || old.thickness != new.thickness { suggestions = [] }
            }
            .sheet(item:$file) { Share(url:$0.url) }
            .confirmationDialog("Änderungen verwerfen?",isPresented:$leaving,titleVisibility:.visible) {
                Button("Verwerfen",role:.destructive) { dismiss() }
            }
        }.interactiveDismissDisabled(edited || busy)
         .onDisappear { work?.cancel() }
    }
}
