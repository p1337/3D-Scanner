import SwiftUI

struct ModelStudio: View {
    private enum Preset:String,CaseIterable {case fast="Schnell",high="HD",custom="Anpassen"}
    @Binding var project:Project
    let points:[Point]
    let source:ScanModel?
    let onApply:(ScanModel,Bool)->Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scanPalette) private var palette
    @EnvironmentObject private var storage:Storage
    @State private var preset=Preset.custom
    @State private var settings=MeshSettings()
    @State private var grid=false
    @State private var expanded=false
    @State private var refining:ScanModel?
    @State private var revision=UUID()
    @State private var wire=false
    @State private var before=false
    @State private var result:ProcessedMesh?
    @State private var previewSettings:MeshSettings?
    @State private var task:Task<Void,Never>?
    @State private var fraction=0.0
    @State private var stage=""
    @State private var note:String?
    @State private var began=false
    @State private var saving=false

    private var canFuse:Bool {project.usedFrameCount>=2}
    private var running:Bool {task != nil}
    private var match:Bool {result != nil && previewSettings==settings}
    private var original:MeshRecipe? {
        guard let source else {return nil}
        return project.meshRecipe ?? MeshRecipe(fusion:source.fusedViews>0,photos:source.photoCount>0 ? 64:0)
    }
    private var shown:ScanModel? {before ? source:(refining ?? result?.model ?? source)}
    private var available:[SurfaceSource] {
        SurfaceSource.allCases.filter {s in
            (s != .depth || canFuse) && (s != .current || source != nil)
        }
    }

    private func select(_ value:Preset) {
        preset=value
        expanded=value == .custom
        let color=project.usedFrameCount>0
        switch value {
        case .fast: settings=MeshSettings(source:.fast,paint:color,images:16)
        case .high:
            let depth=canFuse && project.cleanedGeometry != true
            settings=MeshSettings(source:depth ? .depth:.fast,step:MeshEdit(smooth:1),paint:color,images:64)
        case .custom:break
        }
    }
    private func start() {
        guard !running,!saving else {return}
        let doc=project,data=points,options=settings
        let input=options.source == .current ? source:nil
        let baseline=original
        let already=input==nil ? 0:(baseline?.steps.count ?? 0)
        note=nil
        before=false
        expanded=false
        let token=UUID()
        revision=token
        stage="Modell vorbereiten"
        fraction=0
        result=nil
        previewSettings=nil
        task=Task { @MainActor in
            defer {task=nil;refining=nil}
            let job=Task.detached(priority:.userInitiated) {
                let plan=try options.recipe(startingWith:baseline)
                return try plan.calculate(points:data,project:doc,startingWith:input,completed:already,onGeometry:{ geometry in
                    Task { @MainActor in
                        if running,revision==token {refining=geometry}
                    }
                }) { name,p in
                    Task { @MainActor in
                        if running && revision==token && p>=fraction {stage=name;fraction=p}
                    }
                }
            }
            do {
                let finished=try await withTaskCancellationHandler(operation:{try await job.value},onCancel:{job.cancel()})
                try Task.checkCancellation()
                result=finished
                previewSettings=options
                note=finished.notice
            } catch is CancellationError {note=nil}
            catch {note=error.localizedDescription}
        }
    }

    @MainActor private func apply() {
        guard let result,match,!saving,!running else {return}
        saving=true
        var doc=project
        doc.prepareVersions(pitch:source?.pitch,faces:source?.triangles,photos:source?.photoCount,
                            coverage:source?.photoCoverage,fused:(source?.fusedViews ?? 0)>0)
        doc.addResult(result.recipe,pitch:result.model.pitch,faces:result.model.triangles,
                      photos:result.model.photoCount,coverage:result.model.photoCoverage,
                      before:result.originalCount,edited:true)
        let snapshot=doc
        Task { @MainActor in
            defer {saving=false}
            do {
                let kept=try await Task.detached(priority:.userInitiated) {
                    try snapshot.save()
                    return result.model.remember(snapshot)
                }.value
                guard project.id==snapshot.id else {return}
                project=snapshot
                onApply(result.model,kept)
                if storage.automatic {storage.backup(snapshot)}
                dismiss()
            } catch {note=error.localizedDescription}
        }
    }

    private func displayButton(_ icon:String,_ label:String,active:Binding<Bool>) -> some View {
        Button {active.wrappedValue.toggle()} label:{
            Image(systemName:icon).font(.body.weight(.medium)).frame(width:44,height:44)
                .foregroundStyle(.white).background(active.wrappedValue ? palette.fill:.black.opacity(0.7),in:Circle())
        }.accessibilityLabel(label).accessibilityValue(active.wrappedValue ? "An":"Aus")
    }
    private var preview:some View {
        Viewer(points:points,bounds:project.crop,model:shown,measurement:.constant(""),
               voxel:project.voxelSize ?? 0.01,showWireframe:wire,fitView:true,showGrid:grid,immersive:true)
            .frame(maxWidth:.infinity,maxHeight:.infinity).ignoresSafeArea()
    }
    private var header:some View {
        HStack(spacing:6) {
            VStack(alignment:.leading,spacing:4) {
                if let shown {
                    Text("\(shown.triangles.formatted()) Dreiecke")
                        .font(.subheadline.monospacedDigit().weight(.medium))
                    if shown.photoCount>0 {
                        Text("\(shown.photoCount) Fotos · \(shown.photoCoverage) % texturiert").font(.caption)
                    } else {Text("Punktfarben").font(.caption)}
                } else {Text("\(points.count.formatted()) Punkte").font(.footnote.monospacedDigit())}
            }.padding(.horizontal,12).padding(.vertical,8).background(.black.opacity(0.75),in:RoundedRectangle(cornerRadius:14))
            Spacer(minLength:0)
            displayButton("grid","Bodenraster",active:$grid)
            displayButton("cube.transparent","Drahtmodell",active:$wire)
        }
    }

    private var panel:some View {
        HStack {
            Button {expanded.toggle()} label:{
                Label(expanded ? "Einklappen":"Einstellungen",systemImage:expanded ? "chevron.down":"slider.horizontal.3")
                    .font(.caption.bold()).frame(minHeight:44)
            }.disabled(saving)
            Spacer()
            if result != nil {
                Button {before.toggle()} label:{
                    Label(before ? "Vorher":"Nachher",systemImage:"rectangle.split.2x1")
                        .font(.caption.weight(.semibold)).padding(.horizontal,12).frame(height:44)
                        .foregroundStyle(.white).background(before ? Color.gray.opacity(0.7):palette.fill,in:Capsule())
                }.accessibilityHint("Zwischen Ausgangsmodell und Ergebnis wechseln")
            }
        }
    }

    private func slider(_ label:String,_ number:Binding<Int>,range:ClosedRange<Double>,step:Double,text:String) -> some View {
        VStack(spacing:2) {
            HStack {
                Text(label)
                Spacer()
                Text(text).foregroundStyle(palette.ink).monospacedDigit()
            }.font(.subheadline.weight(.medium))
            Slider(value:Binding(get:{Double(number.wrappedValue)},set:{number.wrappedValue=Int($0.rounded())}),in:range,step:step)
                .accessibilityLabel(label).accessibilityValue(text)
        }
    }
    @ViewBuilder private var inputs:some View {
        if preset == .custom {
            if available.count>1 {
                Picker("Ausgangsdaten",selection:$settings.source) {
                    ForEach(available,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
            }
            if settings.source == .depth && project.cleanedGeometry==true {
                Label("Tiefenbilder können entfernte Punkte wieder einbeziehen.",systemImage:"exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.orange)
            }
            slider("Glätten",$settings.step.smooth,range:0...8,step:1,text:settings.step.smooth==0 ? "Aus":String(settings.step.smooth))
            slider("Dreiecke behalten",$settings.step.keep,range:10...100,step:5,text:"\(settings.step.keep) %")
            if project.usedFrameCount>0 {
                Toggle("Fototextur",isOn:$settings.paint).font(.subheadline.weight(.medium)).tint(palette.fill)
                if settings.paint && project.usedFrameCount>8 {
                    slider("Fotoauswahl",$settings.images,range:8...64,step:8,text:"bis \(min(settings.images,project.usedFrameCount))")
                }
            }
        } else {
            VStack(alignment:.leading,spacing:9) {
                Label(settings.source == .depth ? "Bis zu \(min(DepthFusion.maxViews,project.usedFrameCount)) Tiefenbilder":"Aus der sichtbaren Punktwolke",systemImage:"square.3.layers.3d")
                if settings.paint {
                    Label("Bis zu \(min(settings.images,project.usedFrameCount)) Farbfotos",systemImage:"photo.stack")
                }
                if settings.step.smooth>0 {Label("Leicht glätten",systemImage:"water.waves")}
            }.frame(maxWidth:.infinity,alignment:.leading).font(.subheadline).padding(.top,6)
        }
    }

    @ViewBuilder private var footer:some View {
        if running {
            HStack {
                VStack(alignment:.leading,spacing:6) {
                    HStack {Text(stage);Spacer();Text(fraction,format:.percent.precision(.fractionLength(0)))}
                        .font(.footnote.monospacedDigit())
                    ProgressView(value:fraction)
                }
                Button {task?.cancel()} label:{Image(systemName:"xmark.circle.fill").font(.title2).frame(width:44,height:44)}
                    .accessibilityLabel("Berechnung abbrechen")
            }.padding(.horizontal,10)
        } else {
            if let note {Text(note).font(.footnote).foregroundStyle(.orange).lineLimit(4)}
            if match,let result,result.originalCount != result.model.triangles {
                let actual=Double(result.model.triangles)/Double(max(1,result.originalCount))
                Text("\(result.originalCount.formatted()) → \(result.model.triangles.formatted()) Dreiecke · \(actual,format:.percent.precision(.fractionLength(1)))")
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
            Button {if match {apply()} else {start()}} label:{
                HStack {
                    if saving {ProgressView().tint(.white)}
                    Label(saving ? "Sichern":(match ? "Übernehmen":"Berechnen"),systemImage:match ? "checkmark":"cube")
                        .font(.headline)
                }.frame(maxWidth:.infinity,minHeight:52).foregroundStyle(.white)
                    .background(palette.fill,in:RoundedRectangle(cornerRadius:17))
            }.disabled(saving)
        }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ZStack {
                    preview
                    if expanded && !running {
                        Color.black.opacity(0.04).contentShape(Rectangle()).onTapGesture {expanded=false}
                    }
                    VStack(spacing:6) {
                        if !running {header}
                        Spacer(minLength:0)
                        VStack(spacing:7) {
                            if !running {
                                panel
                                Picker("Verarbeitung",selection:Binding(get:{preset},set:select)) {
                                    ForEach(Preset.allCases,id:\.self) {Text($0.rawValue).tag($0)}
                                }.pickerStyle(.segmented).disabled(saving)
                                if expanded {
                                    ScrollView {
                                        VStack(spacing:10) {inputs}.padding(.horizontal,5)
                                    }.frame(height:min(geo.size.height*0.33,preset == .custom ? (settings.paint ? 292:225):105))
                                        .disabled(saving)
                                }
                            }
                            footer
                        }.padding(9).background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
                    }.padding(.horizontal,12).padding(.vertical,8)
                }
            }
            .toolbarBackground(.hidden,for:.navigationBar)
            .toolbar(running ? .hidden:.visible,for:.navigationBar)
            .navigationTitle("Modell bearbeiten").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("Abbrechen"){task?.cancel();dismiss()}.disabled(saving)
                }
            }
        }.interactiveDismissDisabled(running || saving)
        .onAppear {
            guard !began else {return}
            began=true
            if source==nil {select(.fast)}
            else {
                settings=MeshSettings(source:.current,step:MeshEdit(smooth:1),paint:(source?.photoCount ?? 0)>0,
                                      images:max(8,original?.photos ?? 64))
            }
            #if targetEnvironment(simulator) && DEBUG
            if Fixture.mode=="processing" {
                settings=MeshSettings(source:.current,step:MeshEdit(smooth:2,keep:45),paint:true,images:24)
                previewSettings=settings
                result=fixture
                expanded=true
            }
            #endif
        }
        .onChange(of:settings) { _,_ in note=nil }
        .onDisappear {task?.cancel()}
    }
    #if targetEnvironment(simulator) && DEBUG
    var fixture:ProcessedMesh?
    #endif
}
