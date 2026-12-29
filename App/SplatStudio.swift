import SwiftUI

struct SplatStudio: View {
    let points: [Point]
    let project: Project
    @Environment(\.dismiss) private var dismiss
    @State private var model: SplatAsset?
    @State private var radius: Float = 1
    @State private var dark = true
    @State private var high = false
    @State private var refine = true
    @State private var pendingChanges = false
    @State private var operation: Task<Void,Never>?
    @State private var share: SharedFile?
    @State private var note: String?
    @State private var activity = ""
    @State private var progress = 0.0

    private func calculate() {
        guard operation == nil else { return }
        let data = points, source = project, detail = high, fitting = refine
        progress = 0
        activity = "Form und Ausrichtung schätzen"
        note = nil
        operation = Task { @MainActor in
            defer { operation = nil }
            let worker = Task.detached(priority:.userInitiated) {
                try SplatAsset.generate(data,project:source,detail:detail,refine:fitting) { value in
                    Task { @MainActor in
                        guard operation != nil else { return }
                        progress = value
                        if value >= 0.25 { activity = "Farbe und Deckkraft anpassen" }
                    }
                }
            }
            do {
                let ready = try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
                try Task.checkCancellation()
                model = ready
                pendingChanges = false
                #if targetEnvironment(simulator) && DEBUG
                if Fixture.mode=="splats" { Fixture.report("\(ready.count) oriented gaussians") }
                #endif
            } catch is CancellationError {
                if model==nil { dismiss() }
            } catch {
                note = error.localizedDescription
                #if targetEnvironment(simulator) && DEBUG
                if Fixture.mode=="splats" { Fixture.report(String(describing:error),error:true) }
                #endif
            }
        }
    }

    private func export(_ result: SplatAsset,ply: Bool) {
        guard operation==nil else { return }
        activity = ply ? "Gaussian-PLY schreiben" : "SPLAT schreiben"
        progress = 0
        operation = Task { @MainActor in
            defer { operation = nil }
            do {
                let file = try await Task.detached(priority:.userInitiated) { try result.write(ply:ply) }.value
                try Task.checkCancellation()
                share = SharedFile(url:file)
            } catch is CancellationError {} catch { note = error.localizedDescription }
        }
    }

    private func preview(_ result: SplatAsset) -> some View {
        VStack(spacing:12) {
            SplatViewer(model:result,radius:radius,dark:dark).id(result.id)
                .frame(height:380).clipShape(RoundedRectangle(cornerRadius:20))
                .overlay(alignment:.topTrailing) {
                    Button {
                        dark.toggle()
                    } label: {
                        Image(systemName:dark ? "sun.max" : "moon").foregroundStyle(.white)
                            .frame(width:44,height:44).background(.black.opacity(0.52),in:Circle())
                    }.accessibilityLabel("Hintergrund wechseln").padding(10)
                }
                .overlay(alignment:.bottomLeading) {
                    Text("\(result.count.formatted()) Splats")
                        .font(.caption.bold().monospacedDigit()).foregroundStyle(.white).padding(8)
                        .background(.black.opacity(0.65),in:Capsule()).padding(10).allowsHitTesting(false)
                }
            Text("Ziehen zum Drehen, mit zwei Fingern zoomen oder verschieben. Doppeltippen setzt die Kamera zurück.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("Größe")
                Slider(value:$radius,in:0.45...1.9)
                Text("\(Int((radius*100).rounded())) %").monospacedDigit().frame(minWidth:48)
            }.font(.subheadline)
            Label(result.viewsUsed>0 ? "An \(result.viewsUsed) Farbbilder angepasst" : "Aus der Punktwolke berechnet",
                  systemImage:result.viewsUsed>0 ? "photo.stack" : "cube.transparent")
                .font(.subheadline).foregroundStyle(.mint)
        }
    }

    private var settings: some View {
        VStack(alignment:.leading,spacing:14) {
            Picker("Detailgrad",selection:$high) {
                Text("Standard").tag(false)
                Text("Fein").tag(true)
            }.pickerStyle(.segmented).onChange(of:high) { pendingChanges = true }
            if (project.frameCount ?? 0)>0 {
                Toggle("Mit Farbbildern verfeinern",isOn:$refine)
                    .onChange(of:refine) { pendingChanges = true }
            }
            Text("RaumScan richtet die Splats an der gemessenen Oberfläche aus. Farbaufnahmen können Farbe und Deckkraft verbessern. Die Ansicht nutzt feste Messpositionen und blickunabhängige Farben.")
                .font(.footnote).foregroundStyle(.secondary)
            Text("Die Größe und der Hintergrund gelten für die Vorschau. Die Punktwolke und ihre Maße bleiben unverändert.")
                .font(.footnote).foregroundStyle(.secondary)
        }.padding().background(.white.opacity(0.065),in:RoundedRectangle(cornerRadius:18))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:16) {
                    if let model { preview(model) }
                    else { Color.clear.frame(height:116) }
                    if let note { Text(note).font(.footnote).foregroundStyle(.orange) }
                    settings
                }.padding(.horizontal,16).padding(.bottom,16)
            }
            .disabled(operation != nil)
            .navigationTitle("Gaussian Splatting").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Fertig") { operation?.cancel(); dismiss() } }
            .safeAreaInset(edge:.bottom) {
                if operation==nil {
                    HStack(spacing:12) {
                        if let model, !pendingChanges {
                            Button { export(model,ply:false) } label: {
                                Label("SPLAT",systemImage:"square.and.arrow.up").frame(maxWidth:.infinity)
                            }.buttonStyle(.borderedProminent)
                            Button { export(model,ply:true) } label: {
                                Label("PLY",systemImage:"square.and.arrow.up").frame(maxWidth:.infinity)
                            }.buttonStyle(.bordered)
                        } else {
                            Button(action:calculate) {
                                Label("Splats berechnen",systemImage:"sparkles").frame(maxWidth:.infinity)
                            }.buttonStyle(.borderedProminent)
                        }
                    }.controlSize(.large).padding().background(.bar)
                }
            }
            .overlay {
                if operation != nil {
                    VStack(spacing:18) {
                        if progress>0 { ProgressView(value:progress).frame(width:215) }
                        else { ProgressView() }
                        Text(activity).font(.subheadline.bold())
                        Button("Abbrechen",role:.cancel) { operation?.cancel() }
                    }.padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
                }
            }
            .onAppear { if model==nil { calculate() } }
            .onDisappear { operation?.cancel() }
            .sheet(item:$share) { Share(url:$0.url) }
        }
    }
}
