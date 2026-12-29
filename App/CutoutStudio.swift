import SwiftUI

struct CutoutStudio:View {
    @Binding var project:Project
    let points:[Point]
    @EnvironmentObject private var storage:Storage
    @Environment(\.dismiss) private var dismiss
    @State private var frames=[FrameItem]()
    @State private var index=0
    @State private var bitmap:UIImage?
    @State private var tap:SIMD2<Float>?
    @State private var result:CutoutResult?
    #if targetEnvironment(simulator) && DEBUG
    @State private var options=Fixture.mode=="cutout" ? CutoutSettings(radius:0.12):CutoutSettings()
    #else
    @State private var options=CutoutSettings()
    #endif
    @State private var message=""
    @State private var measurement=""
    @State private var showing3D=false
    @State private var confirm=false
    @State private var running:Task<Void,Never>?
    @State private var jobID:UUID?
    @State private var progress=0.0
    @State private var saving=false

    private var current:FrameItem? {frames.indices.contains(index) ? frames[index]:nil}
    private var busy:Bool {jobID != nil}

    private func changed(keepTap:Bool=true) {
        result=nil
        showing3D=false
        message=""
        measurement=""
        if !keepTap {tap=nil}
    }

    private func load() async {
        let input=project
        do {
            let loaded=try await Task.detached(priority:.userInitiated) {
                let excluded=Set(input.excludedFrames ?? [])
                let items=try input.frames().filter{!excluded.contains($0.id)}
                guard !items.isEmpty else {throw RecordIssue.missing}
                return items
            }.value
            if !Task.isCancelled {frames=loaded}
        } catch {message=error.localizedDescription}
    }

    private func loadBitmap() async {
        bitmap=nil
        changed()
        guard let item=current else {return}
        let method:FrameAppearance=options.vision ? .automatic:.depth
        let image=await Task.detached(priority:.userInitiated) {PhotoTools.calibrated(item,look:method,max:1450)}.value
        guard !Task.isCancelled,current?.id==item.id else {return}
        if image==nil {message="Bild nicht lesbar. Bitte eine andere Ansicht wählen."}
        bitmap=image
        #if targetEnvironment(simulator) && DEBUG
        if Fixture.mode=="cutout" && index==0 {select(SIMD2(0.5,0.22))}
        #endif
    }

    private func start(_ save:Bool) -> (UUID,(Double)->Void) {
        let id=UUID()
        saving=save
        message=""
        jobID=id
        progress=0
        return (id,{ value in
            Task { @MainActor in
                if jobID==id {progress=max(progress,value)}
            }
        })
    }

    private func end(_ id:UUID) {
        if jobID==id {running=nil;jobID=nil;saving=false}
    }

    private func select(_ xy:SIMD2<Float>) {
        guard !busy,let file=current,bitmap != nil else {return}
        changed()
        tap=xy
        let input=project,cloud=points,settings=options
        let (id,report)=start(false)
        running=Task { @MainActor in
            defer {end(id)}
            do {
                let worker=Task.detached(priority:.userInitiated) {
                    try CutoutProcessor.calculate(project:input,points:cloud,source:file,touch:xy,settings:settings,progress:report)
                }
                let outcome=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                try Task.checkCancellation()
                result=outcome
                UISelectionFeedbackGenerator().selectionChanged()
                #if targetEnvironment(simulator) && DEBUG
                if Fixture.mode=="cutout" {
                    let info=try await Task.detached {try Fixture.checkCutout(input,outcome,file)}.value
                    Fixture.report(info)
                }
                #endif
            } catch is CancellationError {message="Auswahl abgebrochen."}
              catch {
                  message=error.localizedDescription
                  #if targetEnvironment(simulator) && DEBUG
                  if Fixture.mode=="cutout" {Fixture.report(String(describing:error),error:true)}
                  #endif
              }
        }
    }

    private func save() {
        guard !busy,let result else {return}
        let input=project
        let (id,report)=start(true)
        running=Task { @MainActor in
            defer {end(id)}
            do {
                let worker=Task.detached(priority:.userInitiated) {
                    try result.volume.save(result.points,project:input,progress:report)
                }
                let copy=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                project=copy
                if storage.automatic {storage.backup(copy)}
                dismiss()
            } catch is CancellationError {message="Sichern abgebrochen."}
              catch {message=error.localizedDescription}
        }
    }

    private func imagePanel(_ image:UIImage) -> some View {
        Color.clear.aspectRatio(image.size,contentMode:.fit)
            .overlay {
                GeometryReader { geo in
                    let size=geo.size
                    ZStack {
                        Image(uiImage:image).resizable()
                        if let layer=result?.overlay {
                            Image(uiImage:layer).resizable().interpolation(.none).opacity(0.43)
                        }
                        if let tap {
                            Circle().stroke(.black.opacity(0.7),lineWidth:5)
                                .overlay(Circle().stroke(.white,lineWidth:2))
                                .frame(width:22,height:22)
                                .position(x:CGFloat(tap.x)*size.width,y:CGFloat(tap.y)*size.height)
                        }
                    }.frame(width:size.width,height:size.height)
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            guard size.width>0,size.height>0 else {return}
                            select(SIMD2(Float(location.x/size.width),Float(location.y/size.height)))
                        }
                        .accessibilityLabel("Im Bild auf das gewünschte Objekt tippen")
                }
            }.clipShape(RoundedRectangle(cornerRadius:13))
    }

    @ViewBuilder private var preview:some View {
        if showing3D,let result {
            Viewer(points:result.points,bounds:result.bounds,model:nil,measurement:$measurement,
                   voxel:project.voxelSize ?? 0.01,pointScale:1.35,fitView:true)
                .id(result.id).clipShape(RoundedRectangle(cornerRadius:16))
                .overlay(alignment:.top) {
                    if !measurement.isEmpty {
                        Text(measurement).font(.footnote.bold()).padding(8)
                            .background(.regularMaterial,in:Capsule()).padding(6).allowsHitTesting(false)
                    }
                }
        } else if let bitmap {imagePanel(bitmap)}
          else if message.isEmpty {ProgressView()}
          else {Image(systemName:"photo.badge.exclamationmark").font(.largeTitle)}
    }

    private var strip:some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal,showsIndicators:false) {
                LazyHStack(spacing:8) {
                    ForEach(frames,id:\.id) { frame in
                        Button {
                            guard let i=frames.firstIndex(where:{$0.id==frame.id}) else {return}
                            if index != i {bitmap=nil;changed(keepTap:false);index=i}
                            showing3D=false
                            withAnimation {reader.scrollTo(frame.id,anchor:.center)}
                        } label:{
                            FramePreview(frame:frame).aspectRatio(0.75,contentMode:.fill)
                                .frame(width:43,height:55).clipShape(RoundedRectangle(cornerRadius:7))
                                .overlay(RoundedRectangle(cornerRadius:7).stroke(Color.accentColor,lineWidth:current?.id==frame.id ? 2:0))
                                .padding(2)
                        }.id(frame.id).accessibilityLabel("Bild \(frame.id)")
                    }
                }
            }.frame(height:61)
        }
    }

    private var settings:some View {
        VStack(spacing:9) {
            HStack {
                Picker("Auswahl",selection:$options.vision) {
                    Text("Auto").tag(true)
                    Text("Nur Tiefe").tag(false)
                }.pickerStyle(.segmented)
                Picker("Radius",selection:$options.radius) {
                    ForEach([Float(0.12),0.25,0.5,1,1.5,2.5,4],id:\.self) { r in
                        Text("Radius \(Int((100*r).rounded())) cm").tag(r)
                    }
                }.accessibilityLabel("Maximaler Radius ab dem gewählten Punkt")
            }
            HStack {
                Text("Dahinter").font(.footnote)
                Slider(value:$options.thickness,in:0...0.8,step:0.01)
                    .accessibilityLabel("Zusätzliche Tiefe hinter dem Motiv")
                Text("\(Int((100*options.thickness).rounded())) cm")
                    .font(.footnote.monospacedDigit()).frame(minWidth:47,alignment:.trailing)
            }
        }
        .onChange(of:options.radius) {_,_ in changed()}
        .onChange(of:options.thickness) {_,_ in changed()}
        .onChange(of:options.vision) {_,_ in changed()}
    }

    @ViewBuilder private var summary:some View {
        if !message.isEmpty {
            Text(message).foregroundStyle(.orange)
        } else if let result {
            let views=result.volume.recognized
            let mode=views>0 ? "Vision · \(views) "+(views==1 ? "Bild":"Bilder"):"LiDAR · Tiefenkanten"
            Text("\(result.points.count.formatted()) Punkte  ·  \(mode)").foregroundStyle(Color.accentColor)
        } else if tap != nil {
            Text("Auswahl mit den geänderten Werten erneut berechnen.").foregroundStyle(.secondary)
        } else {
            Text("Tippe auf dein Motiv. Auto prüft Farbfotos mit Vision und nutzt bei Bedarf nur die Tiefe.").foregroundStyle(.secondary)
        }
    }

    private var action:some View {
        Button {
            if result != nil {confirm=true}
            else if let tap {select(tap)}
        } label:{
            let title=result != nil ? "Als Kopie sichern":(tap==nil ? "Motiv im Bild antippen":"Auswahl berechnen")
            Label(title,systemImage:result != nil ? "plus.square.on.square":"hand.tap")
                .frame(maxWidth:.infinity)
        }.primaryControl().controlSize(.large).disabled(tap==nil || bitmap==nil)
    }

    private var loadingPanel:some View {
        VStack(spacing:16) {
            Text(saving ? "Kopie sichern":"Motiv auswählen").font(.headline)
            ProgressView(value:progress).frame(width:195)
            Button("Abbrechen",role:.cancel) {running?.cancel()}
        }.padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:22))
    }

    var body:some View {
        NavigationStack {
            VStack(spacing:10) {
                HStack {
                    Text("\(frames.isEmpty ? 0:index+1) / \(frames.count)").font(.subheadline.monospacedDigit())
                    Spacer()
                    Picker("Ansicht",selection:$showing3D) {
                        Text("Bild").tag(false)
                        Text("3D").tag(true)
                    }.pickerStyle(.segmented).frame(maxWidth:200).disabled(result==nil)
                }
                preview.frame(maxWidth:.infinity,minHeight:116,maxHeight:.infinity)
                strip
                summary.font(.footnote.weight(.medium)).multilineTextAlignment(.center)
                    .frame(maxWidth:.infinity,minHeight:38)
                settings
                action
            }.padding(.horizontal).padding(.bottom,6)
            .navigationTitle("Motiv freistellen").navigationBarTitleDisplayMode(.inline)
            .toolbar {ToolbarItem(placement:.cancellationAction) {Button("Schließen"){dismiss()}}}
            .disabled(busy)
            .overlay {if busy {loadingPanel}}
            .task {await load()}
            .task(id:(current?.name ?? "")+(options.vision ? "auto":"depth")) {await loadBitmap()}
            .onDisappear {running?.cancel()}
            .confirmationDialog("Freigestelltes Projekt speichern?",isPresented:$confirm,titleVisibility:.visible) {
                Button("Kopie sichern") {save()}
            } message:{
                Text("Das Original bleibt erhalten. Die Kopie enthält die Auswahl und alle unbeschnittenen Einzelbilder mit Tiefenmaske. Zum Teilen ohne Bilder und Standort wähle „Nur sichtbare Punkte und Farben“.")
            }
        }.interactiveDismissDisabled(busy)
    }
}
