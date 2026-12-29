import SwiftUI
import simd

/// Resolve both sets of marks in their original scans. The user must verify a
/// two-colour preview before a combined, independently editable project exists.
struct RegisterStudio: View {
    @Binding var project: Project
    let points: [Point]
    @EnvironmentObject private var storage: Storage
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [Project]?
    @State private var query = ""
    @State private var other: Project?
    @State private var second = [Point]()
    @State private var firstMarks = [V]()
    @State private var secondMarks = [V]()
    @State private var onSecond = false
    @State private var upright = true
    @State private var spheres = false
    @State private var diameter = "100"
    @State private var polish = true
    @State private var withPictures = true
    @State private var activity = ""
    @State private var message = ""
    @State private var status = ""
    @State private var preview: RegistrationOverlay?
    @State private var confirm = false
    @State private var progress = 0.0
    @State private var operation: Task<Project,Error>?
    @FocusState private var keyboard: Bool
    private let letters = ["A","B","C","D","E","F"]

    private var selected: [V] { onSecond ? secondMarks:firstMarks }
    private var selectedProject: Project { onSecond ? (other ?? project):project }
    private var selectedPoints: [Point] { onSecond ? second:points }
    private var voxel: Float { max(project.voxelSize ?? 0.01,other?.voxelSize ?? 0.01) }
    private var total: Int { (project.frameCount ?? 0)+(other?.frameCount ?? 0) }
    private var instruction: String {
        if onSecond && selected.count == firstMarks.count { return "Alle Marken gewählt. Ausrichtung prüfen." }
        if selected.count == letters.count { return "Jetzt den zweiten Scan markieren." }
        let name = letters[min(selected.count,letters.count-1)]
        return onSecond ? "Dieselbe Marke \(name) im zweiten Scan antippen." : "Marke \(name) antippen. Ein großes Dreieck wählen."
    }

    private func open(_ choice: Project) {
        activity = "Punkte laden …"
        message = ""
        Task { @MainActor in
            defer { activity = "" }
            do {
                let data = try await Task.detached(priority:.userInitiated) {
                    try choice.load().filter { choice.crop.contains($0.p) }
                }.value
                guard !data.isEmpty else { throw ScanError.empty }
                second = data
                other = choice
                upright = choice.radius == nil && project.radius == nil
                withPictures = total<=FrameItem.maxCount
                query = ""
            } catch { message = error.localizedDescription }
        }
    }

    private func reset() {
        firstMarks = []
        secondMarks = []
        onSecond = false
        status = ""
        preview = nil
    }
    private func add(_ point: V,_ ray: V) {
        keyboard = false
        guard activity.isEmpty else { return }
        guard selected.count < (onSecond ? firstMarks.count : letters.count) else { status = instruction; return }
        if !spheres { accept(point); return }
        let spacing = selectedProject.voxelSize ?? 0.01
        guard let mm = Float(diameter.replacingOccurrences(of:",",with:".")),
              (20...2000).contains(mm), mm/1000>=5.4*spacing else {
            status = "Durchmesser in mm prüfen. Die Kugel muss mindestens sechs Rasterabstände breit sein."
            return
        }
        let input = selectedPoints
        activity = "Kugel anpassen …"
        Task { @MainActor in
            defer { activity = "" }
            let center = await Task.detached(priority:.userInitiated) {
                SphereMarker.fit(points:input,surface:point,ray:ray,radius:mm/2000,voxel:spacing)?.center
            }.value
            if let center { accept(center) }
            else { status = "Keine klare Kugel. Vorne mittig antippen." }
        }
    }
    private func accept(_ p: V) {
        guard !selected.contains(where:{ simd_distance($0,p)<0.03 }) else {
            status = "Andere Marke wählen. Mindestens 30 mm Abstand halten."
            return
        }
        if onSecond { secondMarks.append(p) }
        else { firstMarks.append(p) }
        status = ""
    }
    private func solve() {
        let a = points,b = second,t = firstMarks,m = secondMarks
        let up = upright,check = polish,size = voxel
        activity = "Scans ausrichten …"
        Task { @MainActor in
            defer { activity = "" }
            do {
                preview = try await Task.detached(priority:.userInitiated) {
                    let result = try ScanRegistration(fixed:a,moving:b,targets:t,marks:m,
                                                      upright:up,polish:check,voxel:size)
                    return RegistrationOverlay(result:result,first:a,second:b)
                }.value
                status = ""
            } catch { message = error.localizedDescription }
        }
    }
    private func save() {
        guard let input = other,let overlay = preview,activity.isEmpty else { return }
        let origin = project,photos = withPictures
        progress = 0
        activity = "Projekt verbinden …"
        let task = Task.detached(priority:.userInitiated) {
            var last: Double = -1
            return try origin.merged(with:input,alignment:overlay.result,keepFrames:photos) { value in
                if value-last>0.01 {
                    last = value
                    Task { @MainActor in progress = value }
                }
            }
        }
        operation = task
        Task { @MainActor in
            defer { activity = ""; operation = nil }
            do {
                let result = try await task.value
                project = result
                if storage.automatic { storage.backup(result) }
                dismiss()
            } catch is CancellationError { status = "Abgebrochen" }
            catch { message = error.localizedDescription }
        }
    }

    private var choose: some View {
        List {
            Section("Ursprung beibehalten") {
                ProjectRow(project:project)
            }
            Section {
                if let choices {
                    if choices.isEmpty {
                        Text("Erstelle zuerst einen zweiten Scan mit überlappenden Flächen oder gemeinsamen Markierungen.")
                    } else {
                        ForEach(choices.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { choice in
                            Button { open(choice) } label: { ProjectRow(project:choice) }.buttonStyle(.plain)
                        }
                    }
                } else { ProgressView() }
            } header: {
                Text("Zweiten Scan wählen")
            } footer: {
                Text("Drei bis sechs Punkte in beiden Scans antippen. Wähle dieselben Ecken oder passende Kugelmitten in gleicher Reihenfolge. Die Originale bleiben erhalten.")
            }
        }.searchable(text:$query,prompt:"Projekte durchsuchen")
    }

    private var pick: some View {
        VStack(spacing:10) {
            HStack {
                Label(selectedProject.name,systemImage:onSecond ? "2.circle.fill":"1.circle.fill")
                    .font(.subheadline.bold()).lineLimit(1)
                    .foregroundStyle(onSecond ? Color.orange:Color.mint)
                Spacer()
                Button("Zurücknehmen",systemImage:"arrow.uturn.backward") {
                    if onSecond { _ = secondMarks.popLast() } else { _ = firstMarks.popLast() }
                    status = ""
                }.labelStyle(.iconOnly).buttonStyle(.bordered).disabled(selected.isEmpty)
            }
            Viewer(points:selectedPoints,bounds:selectedProject.crop,model:nil,measurement:$status,
                   voxel:selectedProject.voxelSize ?? 0.01,references:selected,onReference:add)
                .id(onSecond).frame(minHeight:185,maxHeight:.infinity)
                .clipShape(RoundedRectangle(cornerRadius:16))
                .overlay(alignment:.top) {
                    HStack(spacing:8) {
                        ForEach(0..<(onSecond ? firstMarks.count:max(3,firstMarks.count)),id:\.self) { i in
                            let colors: [Color] = [.orange,.mint,.pink,.cyan,.yellow,.purple]
                            Text(letters[i]).font(.caption.bold()).frame(width:24,height:24)
                                .foregroundStyle(i<selected.count ? Color.black:Color.white)
                                .background(i<selected.count ? colors[i]:Color.gray.opacity(0.45),in:Circle())
                        }
                    }.padding(9).background(.thinMaterial,in:Capsule()).padding(10).allowsHitTesting(false)
                }
            Text(status.isEmpty ? instruction:status)
                .font(.footnote.weight(.medium)).frame(maxWidth:.infinity,alignment:.leading)
                .foregroundStyle(status.isEmpty ? Color.primary:Color.orange)
            ScrollView {
                VStack(spacing:9) {
                    if !onSecond {
                        Picker("Markentyp",selection:$spheres) {
                            Text("Punkte").tag(false)
                            Text("Kugelmitten").tag(true)
                        }.pickerStyle(.segmented).disabled(!firstMarks.isEmpty)
                        if spheres {
                            HStack {
                                Text("Kugeldurchmesser")
                                Spacer()
                                TextField("100",text:$diameter).keyboardType(.decimalPad)
                                    .focused($keyboard).multilineTextAlignment(.trailing)
                                    .frame(width:78).textFieldStyle(.roundedBorder)
                                    .disabled(!firstMarks.isEmpty)
                                Text("mm")
                            }
                        }
                    }
                    Toggle("Senkrechte beibehalten",isOn:$upright)
                    if onSecond { Toggle("Oberflächen fein ausrichten",isOn:$polish) }
                }.font(.subheadline)
            }.frame(height:spheres && !onSecond ? 135:89).scrollDismissesKeyboard(.immediately)
            HStack {
                Button(onSecond ? "Erster Scan":"Projekte") {
                    if onSecond { onSecond = false; secondMarks = []; status = "" }
                    else { other = nil; second = []; reset() }
                }.buttonStyle(.bordered)
                Button {
                    if onSecond { solve() }
                    else { onSecond = true; status = ""; keyboard = false }
                } label: {
                    Text(onSecond ? "Ausrichten":"Zweiter Scan").frame(maxWidth:.infinity)
                }.buttonStyle(.borderedProminent)
                    .disabled(onSecond ? secondMarks.count != firstMarks.count : firstMarks.count<3)
            }.controlSize(.large)
        }.padding(.horizontal).padding(.bottom,8)
    }

    private func verification(_ overlay: RegistrationOverlay) -> some View {
        let result = overlay.result,stats = result.stats
        return VStack(spacing:10) {
            HStack {
                Label("Erster Scan",systemImage:"circle.fill").foregroundStyle(.mint)
                Spacer()
                Label("Zweiter Scan",systemImage:"circle.fill").foregroundStyle(.orange)
            }.font(.caption.weight(.medium))
            Viewer(points:overlay.points,bounds:overlay.bounds,model:nil,measurement:$status,voxel:voxel)
                .frame(minHeight:185,maxHeight:.infinity).clipShape(RoundedRectangle(cornerRadius:16))
            ScrollView {
                VStack(alignment:.leading,spacing:8) {
                    Text(String(format:"Marken · RMS %.1f mm · max. %.1f mm",stats.rms*1000,stats.largest*1000))
                        .font(.subheadline.bold().monospacedDigit())
                    if !result.acceptable {
                        Text("Die Abweichung ist zu groß. Marken kontrollieren und den Maßstab beider Scans prüfen.")
                            .foregroundStyle(.orange)
                    } else if result.refined {
                        Text(String(format:"Oberflächenabgleich · %.0f %% zugeordnet. RMS %.1f → %.1f mm.",
                                    stats.overlap*100,stats.before*1000,stats.after*1000)).foregroundStyle(.mint)
                    } else {
                        Text(polish ? "Keine sichere Verbesserung. Ausrichtung über die Marken." : "Ausrichtung über die Marken.")
                    }
                    Text("Überprüfe die Überlagerung beim Drehen. Die Farben unterscheiden die Scans nur in dieser Vorschau.")
                        .foregroundStyle(.secondary)
                    if total>0 {
                        Toggle("\(total) Einzelbilder übernehmen",isOn:$withPictures)
                            .disabled(total>FrameItem.maxCount)
                        if total>FrameItem.maxCount { Text("Mehr als 20.000 Bilder. Nur die Punktwolke wird verbunden.").foregroundStyle(.orange) }
                    }
                }.font(.footnote).frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:total>0 ? 168:119)
            HStack {
                Button("Zurück") { preview = nil; status = "" }.buttonStyle(.bordered)
                Button { confirm = true } label: { Text("Verbinden").frame(maxWidth:.infinity) }
                    .buttonStyle(.borderedProminent).disabled(!result.acceptable)
            }.controlSize(.large)
        }.padding(.horizontal).padding(.bottom,8)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let preview { verification(preview) }
                else if other != nil { pick }
                else { choose }
            }
            .navigationTitle("Scans verbinden")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Schließen") { dismiss() } }
                if other != nil && preview == nil {
                    ToolbarItem(placement:.primaryAction) { Button("Leeren") { reset() }.disabled(firstMarks.isEmpty) }
                }
            }
        }
        .task {
            do {
                let id = project.id
                choices = try await Task.detached(priority:.userInitiated) { try Project.list().filter { $0.id != id } }.value
            } catch { message = error.localizedDescription }
        }
        .interactiveDismissDisabled(!activity.isEmpty)
        .disabled(!activity.isEmpty)
        .overlay {
            if !activity.isEmpty {
                VStack(spacing:16) {
                    if operation != nil { ProgressView(value:progress).frame(width:180) }
                    else { ProgressView() }
                    Text(activity).font(.subheadline)
                    if operation != nil { Button("Abbrechen",role:.cancel) { operation?.cancel() } }
                }.padding(22).background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
            }
        }
        .alert("Scans verbinden",isPresented:Binding(get:{ !message.isEmpty },set:{ if !$0 { message = "" } })) {
            Button("OK") { message = "" }
        } message: { Text(message) }
        .confirmationDialog("Als neues Projekt sichern?",isPresented:$confirm,titleVisibility:.visible) {
            Button("Scans verbinden") { save() }
        } message: {
            Text("Der Ursprung, die Position und gespeicherte Schnitte stammen vom ersten Scan. Beide Originale bleiben erhalten. Die Kopie enthält die sichtbaren Punkte und auf Wunsch die unbeschnittenen Einzelbilder beider Projekte.")
        }
    }
}

struct RegistrationOverlay {
    let result: ScanRegistration
    let points: [Point]
    let bounds: Bounds
    init(result: ScanRegistration,first: [Point],second: [Point]) {
        self.result = result
        let view = result.preview(first,second)
        points = view.points
        bounds = view.bounds
    }
}
