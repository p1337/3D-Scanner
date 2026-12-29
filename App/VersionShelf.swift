import SwiftUI

struct VersionShelf:View {
    let project:Project
    let quality:ModelQuality
    let select:(UUID)->Void
    let open:(Project)->Void
    let rebuild:()->Void
    let selectPrint:(PrintRecord)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var family=[Project]()
    @State private var confirm=false
    private var entries:[ModelVersion] {project.versions ?? []}

    private func version(_ item:ModelVersion,number:Int)->some View {
        let current=project.selectedVersion==item.id
        return Button {
            dismiss()
            select(item.id)
        } label:{
            HStack(spacing:12) {
                Image(systemName:item.stage.symbol).frame(width:26)
                    .foregroundStyle(current ? Color.accentColor:Color.secondary)
                VStack(alignment:.leading,spacing:4) {
                    HStack {
                        Text(item.stage.name).font(.body.weight(.medium))
                        Spacer()
                        Text(item.date,style:.time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if !item.detail.isEmpty {
                        Text(item.detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if let parent=item.parent,let i=entries.firstIndex(where:{$0.id==parent}),i+2 != number {
                        Text("Abzweig von Stand \(i+1)").font(.caption).foregroundStyle(Color.accentColor)
                    }
                }
                if current {Image(systemName:"checkmark.circle.fill").foregroundStyle(Color.accentColor)}
                else {Text("\(number)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(minWidth:20)}
            }.padding(.vertical,4).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityAddTraits(current ? .isSelected:[])
            .accessibilityIdentifier("history.\(number)")
    }

    var body:some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(entries.indices.reversed()),id:\.self) { i in
                        version(entries[i],number:i+1)
                    }
                }
                if let prints=project.prints,!prints.isEmpty {
                    Section("Druckmodelle") {
                        ForEach(Array(prints.reversed())) { item in
                            Button {
                                selectPrint(item)
                                dismiss()
                            } label:{
                                HStack(spacing:12) {
                                    Image(systemName:"printer.fill").frame(width:26)
                                    VStack(alignment:.leading,spacing:4) {
                                        if item.settings.stand {
                                            let diameter=item.diameter.formatted(.number.precision(.fractionLength(0...1)))
                                            let thickness=item.settings.thickness.formatted(.number.precision(.fractionLength(0...1)))
                                            Text("Sockel · Ø \(diameter) × \(thickness) mm")
                                        } else {Text("Ohne Sockel")}
                                        let height=item.settings.totalHeight.formatted(.number.precision(.fractionLength(0...2)))
                                        Text("\(height) mm · \(item.triangles.formatted()) Dreiecke")
                                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(item.date,style:.time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("history.print")
                        }
                    }
                }
                if !family.isEmpty {
                    Section("Verwandte Projekte") {
                        ForEach(family) { item in
                            Button {dismiss();open(item)} label:{
                                VStack(alignment:.leading,spacing:4) {
                                    Label(item.name,systemImage:item.id==project.parentProjectID ? "arrow.uturn.backward":"square.stack")
                                    Text(item.date,format:.dateTime.day().month().hour().minute().second())
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }.accessibilityIdentifier("history.related")
                        }
                    }
                }
                if project.usedFrameCount>0 {
                    Section {
                        Button {confirm=true} label:{
                            Label("Aus Tiefenbildern neu aufbauen",systemImage:"square.3.layers.3d")
                        }.accessibilityIdentifier("history.rebuild")
                    }
                }
            }
            .navigationTitle("Verlauf")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {ToolbarItem(placement:.cancellationAction){Button("Schließen"){dismiss()}}}
            .confirmationDialog("Punktwolke und Modell als Kopie neu berechnen?",isPresented:$confirm,titleVisibility:.visible) {
                Button("Kopie berechnen · \(quality.name)") {dismiss();rebuild()}
            } message:{
                Text("Verwendet \(project.usedFrameCount) Tiefenbilder. Entfernte Punkte können wieder erscheinen. Das aktuelle Projekt bleibt erhalten.")
            }
        }
        .task {
            #if targetEnvironment(simulator) && DEBUG
            if Fixture.mode=="timeline" {
                Fixture.report("History presented · \(entries.count) steps · \(project.currentVersion?.stage.rawValue ?? "-")")
            }
            #endif
            let key=project.familyID,id=project.id
            family=(try? await Task.detached {
                try Project.list().filter {$0.id != id && $0.familyID==key}
            }.value) ?? []
        }
        .presentationDetents([.medium,.large])
        .presentationDragIndicator(.visible)
    }
}
