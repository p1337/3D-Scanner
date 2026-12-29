import SwiftUI

struct CleanupStudio: View {
    private enum Tool: String, CaseIterable {
        case support = "Boden", part = "Objekt", brush = "Radierer", specks = "Inseln"
        var guide: String {
            switch self {
            case .support: return "Auf Boden oder Tisch tippen. Alles bis knapp über dieser Fläche wird entfernt."
            case .part: return "Tippe auf das Objekt, das bleiben soll. Bei Bedarf vorher die Auflagefläche entfernen."
            case .brush: return "Tippen entfernt Punkte in einer Kugel um den Treffer. Mit zwei Fingern zoomen."
            case .specks: return "Löscht kleine, vom Modell getrennte Punktgruppen."
            }
        }
    }

    @Binding var project: Project
    @EnvironmentObject private var storage: Storage
    @Environment(\.dismiss) private var dismiss
    @State private var selection: CloudSelection
    @State private var settings: CleanOptions
    @State private var tool = Tool.support
    @State private var status = ""
    @State private var busy = false
    @State private var confirmSave = false
    @State private var confirmCancel = false

    init(project: Binding<Project>, points: [Point]) {
        _project = project
        _selection = State(initialValue:CloudSelection(points))
        _settings = State(initialValue:CleanOptions(voxel:project.wrappedValue.voxelSize ?? 0.01))
    }

    private func change(_ op: CloudEdit?, seed: V? = nil, redo: Bool = false) {
        guard !busy else { return }
        busy = true
        status = ""
        let original = selection, options = settings
        Task { @MainActor in
            defer { busy = false }
            do {
                let next = try await Task.detached(priority:.userInitiated) { () -> CloudSelection in
                    var next = original
                    if let op { try next.apply(op,seed:seed,options:options) }
                    else if redo { next.redo() }
                    else { next.undo() }
                    return next
                }.value
                let difference = next.removed-original.removed
                status = difference<0 ? "\(abs(difference).formatted()) wiederhergestellt" : "\(difference.formatted()) Punkte entfernt"
                selection = next
            } catch { status = error.localizedDescription }
        }
    }

    private func tap(_ p: V, _ ray: V) {
        switch tool {
        case .brush: change(.erase,seed:p)
        case .part: change(.keepPart,seed:p)
        case .support: change(.through,seed:p)
        case .specks: status = "Grenze wählen und „Inseln entfernen“ antippen"
        }
    }

    private func save() {
        guard !busy else { return }
        busy = true
        let edits = selection, original = project
        Task { @MainActor in
            defer { busy = false }
            do {
                let result = try await Task.detached(priority:.userInitiated) { try edits.save(original) }.value
                project = result
                if storage.automatic { storage.backup(result) }
                dismiss()
            } catch { status = error.localizedDescription }
        }
    }

    private func distance(_ title: String, value: Binding<Float>, range: ClosedRange<Float>) -> some View {
        VStack(spacing:2) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int((value.wrappedValue*1000).rounded())) mm").monospacedDigit()
            }.font(.subheadline)
            Slider(value:value,in:range,step:0.001).accessibilityLabel(title)
        }
    }

    @ViewBuilder private var controls: some View {
        switch tool {
        case .brush:
            distance("Radius",value:$settings.radius,range:0.005...0.25)
        case .part:
            distance("Verbindungsraster",value:$settings.cell,range:0.003...0.06)
            Button("Größtes Objekt behalten",systemImage:"cube.fill") { change(.largest) }
        case .support:
            distance("Rand über der Fläche",value:$settings.margin,range:0...0.06)
            Button("Boden automatisch entfernen",systemImage:"wand.and.stars") { change(.floor) }
        case .specks:
            distance("Verbindungsraster",value:$settings.cell,range:0.003...0.06)
            Picker("Mindestens",selection:$settings.minimum) {
                ForEach([Int32(5),15,30,100,500,2000],id:\.self) { Text("Ab \($0) Punkten").tag($0) }
            }
            Button("Inseln entfernen",systemImage:"sparkles") { change(.specks) }
        }
    }

    private var actions: some View {
        HStack {
            VStack(alignment:.leading,spacing:4) {
                Text("\(selection.displayed.count.formatted()) Punkte").font(.subheadline.bold())
                Text("\(selection.removed.formatted()) entfernt").font(.caption).foregroundStyle(.secondary)
            }.monospacedDigit()
            Spacer()
            Button("Rückgängig",systemImage:"arrow.uturn.backward") { change(nil) }
                .disabled(!selection.canUndo)
            Button("Wiederholen",systemImage:"arrow.uturn.forward") { change(nil,redo:true) }
                .disabled(!selection.canRedo)
        }.buttonStyle(.bordered).labelStyle(.iconOnly)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing:12) {
                Viewer(points:selection.displayed,bounds:project.crop,model:nil,measurement:$status,
                       voxel:project.voxelSize ?? 0.01,onReference:tap,selectionID:selection.revision)
                    .frame(minHeight:210,maxHeight:.infinity)
                    .clipShape(RoundedRectangle(cornerRadius:18))
                    .overlay(alignment:.top) {
                        if !status.isEmpty {
                            Text(status).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
                                .padding(10).background(.regularMaterial,in:RoundedRectangle(cornerRadius:14))
                                .padding(10).allowsHitTesting(false)
                        }
                    }
                actions
                Picker("Werkzeug",selection:$tool) {
                    ForEach(Tool.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).onChange(of:tool) { _,_ in status = "" }
                ScrollView {
                    VStack(spacing:9) {
                        Text(tool.guide).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth:.infinity,alignment:.leading)
                        controls
                    }.buttonStyle(.bordered)
                }.frame(height:tool == .specks ? 186 : 164)
                Button { confirmSave = true } label: {
                    Label("Als Kopie sichern",systemImage:"plus.square.on.square")
                        .frame(maxWidth:.infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(selection.removed==0)
            }.padding(.horizontal).padding(.bottom,8)
            .navigationTitle("Punkte bearbeiten").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("Schließen") { if selection.removed>0 { confirmCancel = true } else { dismiss() } }
                }
            }
            .disabled(busy)
            .overlay { if busy { ProgressView().padding(24).background(.regularMaterial,in:Circle()) } }
            .confirmationDialog("Bereinigtes Projekt speichern?",isPresented:$confirmSave,titleVisibility:.visible) {
                Button("Kopie sichern") { save() }
            } message: {
                Text("Das Original bleibt erhalten. Die Kopie enthält den sichtbaren Ausschnitt und alle ursprünglichen Einzelbilder. Beim Neuberechnen aus Bildern können entfernte Punkte wieder erscheinen.")
            }
            .confirmationDialog("Änderungen verwerfen?",isPresented:$confirmCancel,titleVisibility:.visible) {
                Button("Verwerfen",role:.destructive) { dismiss() }
            }
        }.interactiveDismissDisabled(busy || selection.removed>0)
    }
}
