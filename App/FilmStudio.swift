import SwiftUI

private struct FilmPreview:View {
    let scene:FilmScene
    let camera:Orbit.Camera
    let failed:()->Void
    @Environment(\.scenePhase) private var phase
    @State private var displayed:CGImage?
    @State private var pending:Orbit.Camera?
    @State private var frames:FilmFrames?
    @State private var task:Task<Void,Never>?
    @State private var generation=UUID()

    // At most one frame in flight and one requested position. Fast scrubbing
    // drops intermediate positions, never the final camera or the first frame.
    private func request() {
        pending=camera
        guard task==nil,phase != .background else {return}
        let renderer=frames ?? FilmFrames(scene)
        frames=renderer
        let key=generation
        task=Task { @MainActor in
            defer {if generation==key {task=nil}}
            do {
                while let next=pending,!Task.isCancelled {
                    pending=nil
                    let image=try await renderer.render(next)
                    try Task.checkCancellation()
                    displayed=image
                }
            } catch is CancellationError {}
            catch {if !Task.isCancelled {failed()}}
        }
    }

    private func suspend() {
        generation=UUID()
        task?.cancel()
        task=nil
        pending=nil
    }

    var body:some View {
        Color(red:0.041,green:0.06,blue:0.081)
            .overlay {
                if let displayed {Image(decorative:displayed,scale:1).resizable()}
                else {ProgressView()}
            }
            .onAppear {request()}
            .onChange(of:camera){_,_ in request()}
            .onChange(of:phase){_,value in
                if value == .active {request()} else {suspend()}
            }
            .onDisappear {suspend()}
    }
}

struct FilmStudio:View {
    let project:Project
    let points:[Point]
    let surface:ScanModel?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var path:CameraPath?
    @State private var available:ScanModel?
    @State private var scene:FilmScene?
    @State private var position=0.0
    @State private var playing=false
    @State private var edit=FilmRange()
    @State private var shape=FilmShape.upright
    @State private var duration=8
    @State private var progress:Double?
    @State private var operation:Task<Void,Never>?
    @State private var error:String?
    @State private var share:SharedFile?

    private var running:Bool { progress != nil }
    private var elapsed:Double {
        let f=min(1,max(0,(position-edit.start)/(edit.end-edit.start)))
        return (edit.reverse ? 1-f:f)*Double(duration)
    }

    private func prepare() async {
        playing=false
        scene=nil
        error=nil
        let setting=shape
        let doc=project,data=points,current=available ?? surface
        let route=path
        let worker=Task.detached(priority:.userInitiated) { () throws -> (CameraPath,ScanModel,FilmScene) in
            let plan:CameraPath
            if let route {plan=route} else {plan=try CameraPath.load(doc)}
            try Task.checkCancellation()
            let model:ScanModel
            if let current {model=current}
            else {model=try ScanModel(data,voxel:doc.voxelSize ?? 0.01)}
            try Task.checkCancellation()
            return (plan,model,try FilmScene(model:model,width:setting.width,height:setting.height))
        }
        do {
            let result=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
            try Task.checkCancellation()
            path=result.0
            available=result.1
            scene=result.2
        } catch is CancellationError {}
        catch {self.error=error.localizedDescription}
    }

    private func play() async {
        guard playing else {return}
        let initial=position
        let rate=(edit.end-edit.start)*(edit.reverse ? -1:1)/Double(duration)
        let start=ProcessInfo.processInfo.systemUptime
        while playing && !Task.isCancelled {
            let now=initial+(ProcessInfo.processInfo.systemUptime-start)*rate
            position=max(edit.start,min(edit.end,now))
            if (rate>0 && now>=edit.end) || (rate<0 && now<=edit.start) {
                playing=false
                return
            }
            do { try await Task.sleep(nanoseconds:33_333_333) } catch {return}
        }
    }

    private func preview(_ path:CameraPath,_ scene:FilmScene) -> some View {
        let camera=path.camera(fraction:position,aspect:shape.aspect,zoom:edit.zoom)
        return VStack(spacing:10) {
            FilmPreview(scene:scene,camera:camera,failed:{error="Vorschau unterbrochen. Versuche ein anderes Format."})
                .id(ObjectIdentifier(scene))
                .aspectRatio(CGFloat(shape.aspect),contentMode:.fit)
                .frame(maxWidth:.infinity,maxHeight:385)
                .clipShape(RoundedRectangle(cornerRadius:18))
                .accessibilityLabel("Vorschau der Kamerafahrt")
            HStack(spacing:14) {
                Button {
                    if !playing && (position<=edit.start || position>=edit.end) {position=edit.position(0)}
                    playing.toggle()
                } label: {
                    Image(systemName:playing ? "pause.fill":"play.fill").frame(width:44,height:44)
                        .background(Color.accentColor.opacity(0.18),in:Circle())
                }.accessibilityLabel(playing ? "Pause":"Abspielen")
                VStack(spacing:0) {
                    Slider(value:$position,in:0...1,onEditingChanged:{_ in playing=false})
                        .accessibilityLabel("Kameraposition")
                    GeometryReader { geo in
                        ZStack(alignment:.leading) {
                            Capsule().fill(.white.opacity(0.15))
                            Capsule().fill(Color.accentColor).frame(width:geo.size.width*CGFloat(edit.end-edit.start))
                                .offset(x:geo.size.width*CGFloat(edit.start))
                        }
                    }.frame(height:4).padding(.horizontal,3)
                }
                Text(elapsed.formatted(.number.precision(.fractionLength(1)))+" s")
                    .font(.subheadline.monospacedDigit()).frame(minWidth:57)
            }
            HStack {
                Button("Ab hier",systemImage:"arrow.right.to.line") {edit.start=position}
                    .disabled(position>edit.end-0.01)
                Button("Bis hier",systemImage:"arrow.left.to.line") {edit.end=position}
                    .disabled(position<edit.start+0.01)
                Spacer()
                Button {edit=FilmRange();position=0} label:{ Image(systemName:"arrow.counterclockwise") }
                    .accessibilityLabel("Auswahl zurücksetzen")
            }.font(.subheadline).buttonStyle(.bordered).disabled(playing)
            HStack {
                Text("\(path.count) Ansichten")
                Spacer()
                Text(path.distance.formatted(.number.precision(.fractionLength(2)))+" m")
                if path.cuts>0 {Text("· \(path.cuts) Schnitte")}
            }.font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var controls:some View {
        VStack(spacing:15) {
            Picker("Format",selection:$shape) {
                ForEach(FilmShape.allCases,id:\.self) { value in Text(value.rawValue).tag(value) }
            }.pickerStyle(.segmented)
            Picker("Dauer",selection:$duration) {
                ForEach([8,15,30],id:\.self) { value in Text("\(value) s").tag(value) }
            }.pickerStyle(.segmented)
            HStack {
                Image(systemName:"minus.magnifyingglass")
                Slider(value:$edit.zoom,in:0.7...1.5,step:0.05).accessibilityLabel("Zoom")
                Image(systemName:"plus.magnifyingglass")
            }
            Toggle("Rückwärts",isOn:$edit.reverse)
            Text("RaumScan berechnet die Fahrt aus den gespeicherten Kamerapositionen und dem 3D-Modell. Die grüne Linie zeigt den gewählten Abschnitt. Bei größeren Sprüngen schneidet das Video zur nächsten Ansicht. Lücken im Modell bleiben sichtbar.")
                .font(.footnote).foregroundStyle(.secondary)
            Text("\(shape.width) × \(shape.height) · 30 Bilder/s · H.264 · ohne Ton")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }.disabled(playing)
    }

    private func export() {
        guard !running,let path,let scene else {return}
        playing=false
        error=nil
        let trim=edit,aspect=shape.aspect,frames=duration*30
        progress=0
        operation=Task { @MainActor in
            defer {operation=nil;progress=nil}
            do {
                let url=try await Turntable.write(scene:scene,frames:frames,view:{ t in
                    path.camera(fraction:trim.position(t),aspect:aspect,zoom:trim.zoom)
                }) { fraction in
                    Task { @MainActor in if running {progress=fraction} }
                }
                try Task.checkCancellation()
                share=SharedFile(url:url)
            } catch is CancellationError {}
            catch {self.error=error.localizedDescription}
        }
    }

    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:20) {
                    if let error {Text(error).foregroundStyle(.orange)}
                    if let path,let scene {
                        preview(path,scene)
                        controls
                    } else if error==nil {ProgressView("Kamerafahrt wird vorbereitet …").padding(.top,40)}
                }.padding().disabled(running)
            }
            .navigationTitle("Kamerafahrt").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.topBarLeading) {Button("Fertig"){dismiss()}.disabled(running)} }
            .safeAreaInset(edge:.bottom) {
                if let progress {
                    HStack {
                        ProgressView("MP4 wird erstellt",value:progress)
                        Button("Abbrechen") {operation?.cancel()}
                    }.padding().background(.bar)
                } else if scene != nil {
                    Button(action:export) {
                        Label("MP4 exportieren",systemImage:"square.and.arrow.up").frame(maxWidth:.infinity)
                    }.primaryControl().controlSize(.large).padding().background(.bar)
                }
            }
            .task(id:shape){await prepare()}
            .task(id:playing){await play()}
            .onChange(of:phase){_,value in if value != .active {playing=false}}
            .onDisappear {playing=false;operation?.cancel()}
            .sheet(item:$share) {Share(url:$0.url)}
            .interactiveDismissDisabled(running)
        }
    }
}
