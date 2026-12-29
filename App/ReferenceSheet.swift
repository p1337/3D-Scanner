import SwiftUI
import simd

struct ReferenceSheet: View {
    @Binding var project: Project
    let points: [Point]
    let visible: [Point]
    @EnvironmentObject private var storage: Storage
    @Environment(\.dismiss) private var dismiss
    @State private var count = 2
    @State private var spheres = false
    @State private var marks = [V]()
    @State private var message = "Erste Referenz antippen"
    @State private var distances = ["","",""]
    @State private var diameter = "100"
    @State private var working = false
    @State private var confirm = false
    @State private var problem: String?
    @FocusState private var editing: Bool
    private let names = ["A – B","A – C","B – C"]
    private var measured: [Float] { ScaleFit.lengths(marks) }

    private func meters(_ input: String) -> Float? {
        guard let value = Float(input.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:",",with:".")),
              value.isFinite else { return nil }
        return value/1000
    }

    private var fit: ScaleFit? {
        guard marks.count == count else { return nil }
        let known = distances.prefix(measured.count).compactMap(meters)
        return ScaleFit(markers:marks,meters:known)
    }

    private func clear() {
        marks = []
        message = spheres ? "Mitte der ersten Kugel antippen" : "Erste Referenz antippen"
    }

    private func add(_ point: V,_ ray: V) {
        editing = false
        guard !working else { return }
        guard marks.count<count else { message = "Für eine neue Auswahl „Leeren“ wählen"; return }
        if !spheres { accept(point,detail:""); return }
        guard let size = meters(diameter), size>=0.02, size<=2 else {
            message = "Kugeldurchmesser in mm eintragen"
            return
        }
        let data = visible, voxel = project.voxelSize ?? 0.01
        guard size>=voxel*5.4 else {
            message = "Kugel zu klein für dieses Punktraster"
            return
        }
        working = true
        Task { @MainActor in
            defer { working = false }
            let match = await Task.detached(priority:.userInitiated) {
                SphereMarker.fit(points:data,surface:point,ray:ray,radius:size/2,voxel:voxel)
            }.value
            guard let match else {
                message = "Keine eindeutige Kugel · vorne mittig antippen"
                return
            }
            accept(match.center,detail:String(format:"%d Treffer · RMS %.1f mm",match.inliers,match.rms*1000))
        }
    }

    private func accept(_ point: V,detail: String) {
        guard !marks.contains(where: { simd_distance($0,point)<0.03 }) else {
            message = "Andere Referenz wählen · mindestens 30 mm Abstand"
            return
        }
        marks.append(point)
        let next = marks.count==count ? "Sollmaße unten eintragen" : (marks.count==1 ? "Jetzt B antippen" : "Jetzt C antippen")
        message = detail.isEmpty ? next : detail+"\n"+next
    }

    private func apply(_ fit: ScaleFit) {
        guard !working, fit.maxRelativeError < 0.05 else { return }
        working = true
        let input = points, original = project
        Task { @MainActor in
            defer { working = false }
            do {
                let copy = try await Task.detached(priority:.userInitiated) { try original.calibrated(points:input,fit:fit) }.value
                project = copy
                if storage.automatic { storage.backup(copy) }
                dismiss()
            } catch { problem = error.localizedDescription }
        }
    }

    private var pickers: some View {
        VStack(spacing:12) {
            Picker("Anzahl",selection:$count) {
                Text("2 Referenzen").tag(2)
                Text("3 Referenzen").tag(3)
            }.pickerStyle(.segmented)
            Picker("Markentyp",selection:$spheres) {
                Text("Punkte").tag(false)
                Text("Kugelmitten").tag(true)
            }.pickerStyle(.segmented)
            if spheres {
                HStack {
                    Text("Kugeldurchmesser")
                    Spacer()
                    TextField("100",text:$diameter).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        .frame(maxWidth:90).textFieldStyle(.roundedBorder).focused($editing)
                    Text("mm")
                }.font(.subheadline)
            }
            Text(spheres ? "Tippe mittig auf jede gleich große Kugel. Aus der sichtbaren Oberfläche schätzt RaumScan den Mittelpunkt." :
                 "Tippe auf deutlich erkennbare Marken, etwa drei Würfelecken. Bei drei Referenzen sollten die Punkte ein breites Dreieck bilden.")
                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
        }
    }

    private func input(_ i: Int) -> some View {
        HStack {
            VStack(alignment:.leading,spacing:4) {
                Text(names[i]).font(.subheadline.bold())
                if measured.indices.contains(i) {
                    Text(String(format:"Ist %.1f mm",measured[i]*1000)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer()
            TextField("Soll",text:$distances[i]).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .monospacedDigit().frame(maxWidth:112).textFieldStyle(.roundedBorder).focused($editing)
                .accessibilityLabel("Sollabstand \(names[i]) in Millimetern")
            Text("mm").foregroundStyle(.secondary)
        }.padding(.vertical,4)
    }

    @ViewBuilder private var summary: some View {
        if let fit {
            VStack(alignment:.leading,spacing:7) {
                Text(String(format:"Faktor %.5f  ·  %+.2f %%",fit.factor,(fit.factor-1)*100))
                    .font(.headline.monospacedDigit())
                if marks.count==3 {
                    Text(String(format:"Größter Restfehler %.1f mm",fit.largestResidual*1000)).font(.subheadline)
                    if fit.maxRelativeError >= 0.05 {
                        Text("Die Sollabstände passen nicht zusammen. Bitte Marken und Maße prüfen.").foregroundStyle(.orange)
                    }
                } else {
                    Text("Eine Strecke bestimmt den Faktor. Für eine zusätzliche Kontrolle wähle drei Punkte.").font(.footnote)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
                .padding().background(Color.accentColor.opacity(0.10),in:RoundedRectangle(cornerRadius:16))
        } else if marks.count == count {
            Text("Trage die bekannten Abstände in mm ein. Strecke ab 30 mm, Faktor zwischen 0,5 und 2. Drei Referenzen müssen ein Dreieck bilden.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:14) {
                    pickers
                    Viewer(points:visible,bounds:project.crop,model:nil,measurement:$message,references:marks,onReference:add)
                        .frame(height:320).clipShape(RoundedRectangle(cornerRadius:20))
                    HStack {
                        Text(message).font(.footnote).foregroundStyle(Color.accentColor)
                        Spacer()
                        Button("Zurück",systemImage:"arrow.uturn.backward") {
                            if !marks.isEmpty { marks.removeLast(); message = "Referenz erneut wählen" }
                        }.labelStyle(.iconOnly).disabled(marks.isEmpty)
                        Button("Leeren") { clear() }.disabled(marks.isEmpty)
                    }.buttonStyle(.bordered)
                    HStack {
                        Label("A",systemImage:"circle.fill").foregroundStyle(.orange)
                        Label("B",systemImage:"circle.fill").foregroundStyle(Color.accentColor)
                        if count==3 { Label("C",systemImage:"circle.fill").foregroundStyle(.pink) }
                        Spacer()
                        Text("Maße in Millimetern").foregroundStyle(.secondary)
                    }.font(.caption.bold())
                    ForEach(0..<(count==2 ? 1 : 3),id:\.self) { i in input(i) }
                    summary
                    Text("Die Abstände werden gleichmäßig in allen Achsen skaliert. Kameraursprung und Ausrichtung bleiben erhalten. Lokale Verformungen werden dadurch nicht korrigiert.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding()
            }
            .onChange(of:count) { clear() }
            .onChange(of:spheres) { clear() }
            .onChange(of:diameter) { if spheres { clear() } }
            .scrollDismissesKeyboard(.interactively)
            .disabled(working)
            .navigationTitle("Maßstab prüfen").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) { Button("Schließen") { dismiss() }.disabled(working) }
                ToolbarItemGroup(placement:.keyboard) { Spacer(); Button("Fertig") { editing = false } }
            }
            .safeAreaInset(edge:.bottom) {
                Button {
                    if let fit {
                        if abs(fit.factor-1)>0.1 { confirm = true } else { apply(fit) }
                    }
                } label: {
                    if working { ProgressView().frame(maxWidth:.infinity) }
                    else { Label("Kalibrierte Kopie",systemImage:"square.on.square").frame(maxWidth:.infinity) }
                }.primaryControl().controlSize(.large).padding().background(.bar)
                    .disabled(working || (fit?.maxRelativeError ?? 1)>=0.05)
            }
            .confirmationDialog("Maßstab um mehr als 10 % ändern?",isPresented:$confirm) {
                Button("Kopie erzeugen") { if let fit { apply(fit) } }
            } message: { Text("Große Abweichungen können durch eine falsche Einheit oder einen falsch gewählten Punkt entstehen. Das Original bleibt erhalten.") }
            .alert("Maßstab",isPresented:Binding(get:{ problem != nil },set:{ if !$0 { problem = nil } })) {
                Button("OK") { problem = nil }
            } message: { Text(problem ?? "") }
        }.interactiveDismissDisabled(working)
    }
}
