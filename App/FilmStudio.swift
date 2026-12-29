import SwiftUI
import UIKit

struct FilmStudio:View {
    @Binding var project:Project
    let points:[Point]
    let surface:ScanModel?
    @EnvironmentObject private var storage:Storage
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var path:CameraPath?
    @State private var directed:DirectorPath?
    @State private var selected:UUID?
    @State private var available:ScanModel?
    @State private var scene:FilmScene?
    @State private var position=0.0
    @State private var playing=false
    @State private var move=false
    @State private var edit=FilmSettings()
    @State private var progress:Double?
    @State private var operation:Task<Void,Never>?
    @State private var generation=UUID()
    @State private var error:String?
    @State private var share:SharedFile?
    @State private var completed:URL?
    @State private var recorder=false
    @State private var confirmRemoval=false
    @State private var firstLoad=true
    @State private var retry=0

    private var running:Bool { progress != nil }
    private var ready:Bool {edit.motion != .path || directed != nil || path != nil}
    private var routes:[SavedFlight] {project.flights ?? []}
    private var remaining:Int {2400-routes.reduce(0,{$0+$1.samples.count})}
    private var currentRoute:SavedFlight? {routes.first{$0.id==selected}}
    private var plan:FilmPlan? {
        guard let model=available else {return nil}
        return FilmPlan(edit:edit,bounds:model.extent,pitch:model.pitch,origin:project.scanAxes?.origin ?? .zero,
                        path:path,custom:directed)
    }

    private func prepare() async {
        playing=false
        error=nil
        let setting=edit.shape
        let doc=project,data=points,current=available ?? surface
        let route=path,shared=scene,load=firstLoad
        let worker=Task.detached(priority:.userInitiated) { () throws -> (CameraPath?,ScanModel,FilmScene) in
            let measured=load && doc.usedFrameCount>=2 ? (try? CameraPath.load(doc)):route
            try Task.checkCancellation()
            let model:ScanModel
            if let current {model=current}
            else if let recipe=doc.meshRecipe {
                model=try recipe.calculate(points:data,project:doc){_,_ in}.model
            } else {model=try ScanModel(data,voxel:doc.voxelSize ?? 0.01)}
            try Task.checkCancellation()
            let size=setting.previewSize
            return (measured,model,try FilmScene(model:model,width:size.width,height:size.height,sharing:shared))
        }
        do {
            let result=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
            try Task.checkCancellation()
            path=result.0
            available=result.1
            scene=result.2
            if firstLoad {
                firstLoad=false
                if path==nil,let first=routes.first {select(first)}
                #if DEBUG && targetEnvironment(simulator)
                if Fixture.mode=="flight" {edit.choose(.path)}
                if Fixture.mode=="studio" {
                    edit.duration=32;edit.loops=3;edit.normalFade=true;edit.bounce=true
                    edit.field=71;edit.quality = .uhd;position=0.29
                }
                #endif
            }
            playing=ready
        } catch is CancellationError {}
        catch {if !Task.isCancelled {self.error=error.localizedDescription;scene=nil}}
    }

    private func play() async {
        guard playing,ready else {return}
        var last=ProcessInfo.processInfo.systemUptime
        while playing && !Task.isCancelled {
            let now=ProcessInfo.processInfo.systemUptime
            let t=position+(now-last)/Double(edit.duration)
            last=now
            if t>=1 && !edit.isSeamless {position=1;playing=false;return}
            position=t-floor(t)
            do {try await Task.sleep(nanoseconds:33_333_333)} catch {return}
        }
    }

    private var mode:Binding<FilmMotion> {
        Binding(get:{edit.motion},set:{ value in
            guard edit.motion != value else {return}
            edit.choose(value)
            position=0
            move=false
            playing=ready
        })
    }

    private var transport:some View {
        HStack(spacing:12) {
            Button {
                if position>=1 {position=0}
                playing.toggle()
            } label:{
                Image(systemName:playing ? "pause.fill":"play.fill").frame(width:42,height:42)
                    .background(Color.accentColor.opacity(0.13),in:Circle())
            }.accessibilityLabel(playing ? "Pause":"Abspielen")
            Slider(value:$position,in:0...1,onEditingChanged:{_ in playing=false})
                .accessibilityLabel("Filmposition")
                .accessibilityValue("\(Int(position*Double(edit.duration))) Sekunden")
            Text(String(format:"%.1f / %d s",position*Double(edit.duration),edit.duration))
                .font(.footnote.monospacedDigit()).frame(minWidth:77).lineLimit(1)
        }.disabled(!ready)
    }

    private func select(_ route:SavedFlight?) {
        do {
            let new=try route.map{try DirectorPath($0)}
            directed=new
            selected=route?.id
            edit.trim=FilmRange()
            edit.zoom=1
            position=0
            playing=ready
        } catch {self.error=error.localizedDescription}
    }

    private func store(_ updates:[SavedFlight]) throws {
        let saved=try project.storingFlights(updates)
        project.flights=saved.flights
        if storage.automatic {storage.backup(saved)}
    }
    private func removeRoute() {
        guard let selected else {return}
        let kept=routes.filter{$0.id != selected}
        do {try store(kept);select(path==nil ? kept.first:nil)}
        catch {self.error=error.localizedDescription}
    }

    private var routeControls:some View {
        VStack(spacing:12) {
            HStack {
                if ready {
                    Menu {
                        if path != nil {Button("Scanweg",systemImage:"camera") {select(nil)}}
                        ForEach(routes) {record in
                            Button(record.name,systemImage:record.id==selected ? "checkmark":"video") {select(record)}
                        }
                    } label:{
                        Label(currentRoute?.name ?? "Scanweg",systemImage:"chevron.up.chevron.down")
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button("Aufnehmen",systemImage:"record.circle") {
                    playing=false
                    if remaining<8 || routes.count>=8 {error=FlightError.full.localizedDescription}
                    else {recorder=true}
                }
                if selected != nil {
                    Button(role:.destructive) {playing=false;confirmRemoval=true} label:{
                        Image(systemName:"trash")
                    }.accessibilityLabel("Eigene Fahrt löschen")
                }
            }.buttonStyle(.bordered)
            if ready {
                HStack {
                    Text("\(directed?.count ?? path?.count ?? 0) Positionen")
                    if directed==nil,let path,path.cuts>0 {Text("· \(path.cuts) Schnitte")}
                    Spacer()
                    Text(String(format:"%.2f m",directed?.distance ?? path?.distance ?? 0))
                }.font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                Toggle("Kamerabewegung glätten",isOn:$edit.smooth)
                trimControls
            } else {
                Text("Kein auswertbarer Scanweg. Nimm eine eigene Kamerafahrt im Modell auf.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func number(_ title:String,_ value:Binding<Float>,_ range:ClosedRange<Float>,
                        step:Float=1,unit:String="°",precision:Int=0) -> some View {
        HStack(spacing:10) {
            Text(title).font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
            Slider(value:value,in:range,step:step,onEditingChanged:{begin in if begin {playing=false}})
                .accessibilityLabel(title)
            Text(String(format:"%.*f",precision,value.wrappedValue)+unit).font(.footnote.monospacedDigit())
                .frame(minWidth:47,alignment:.trailing)
        }
    }
    private var trimControls:some View {
        VStack(spacing:0) {
            HStack {
                Text("Ausschnitt").font(.subheadline.weight(.medium))
                Spacer()
                Button("Ganzer Pfad"){edit.trim=FilmRange();position=0;playing=false}.font(.footnote)
            }
            HStack {
                Text("Von").font(.footnote).frame(width:30,alignment:.leading)
                Slider(value:Binding(get:{edit.trim.start},set:{
                    playing=false;edit.trim.start=min(edit.trim.end-0.01,$0);position=edit.endpoint(false)
                }),in:0...1,step:0.01).accessibilityLabel("Pfadanfang")
                Text("\(Int((edit.trim.start*100).rounded())) %").frame(minWidth:47,alignment:.trailing)
            }
            HStack {
                Text("Bis").font(.footnote).frame(width:30,alignment:.leading)
                Slider(value:Binding(get:{edit.trim.end},set:{
                    playing=false;edit.trim.end=max(edit.trim.start+0.01,$0)
                    position=edit.endpoint(true)
                }),in:0...1,step:0.01).accessibilityLabel("Pfadende")
                Text("\(Int((edit.trim.end*100).rounded())) %").frame(minWidth:47,alignment:.trailing)
            }
        }.font(.footnote.monospacedDigit())
    }

    private var formatSettings:some View {
        VStack(spacing:12) {
            Picker("Format",selection:$edit.shape) {
                ForEach(FilmShape.allCases,id:\.self) {Text($0.rawValue).tag($0)}
            }.pickerStyle(.segmented)
            Picker("Auflösung",selection:$edit.quality) {
                ForEach(FilmQuality.allCases,id:\.self) {Text($0.rawValue).tag($0)}
            }.pickerStyle(.segmented)
            HStack {
                Text("Dauer")
                Slider(value:Binding(get:{Double(edit.duration)},set:{edit.duration=Int($0.rounded())}),
                       in:2...60,step:1).accessibilityLabel("Dauer in Sekunden")
                Text("\(edit.duration) s").monospacedDigit().frame(minWidth:43,alignment:.trailing)
            }
            Stepper(value:$edit.loops,in:1...8) {
                LabeledContent(edit.motion == .orbit || edit.motion == .panorama ? "Drehungen":"Durchläufe",
                               value:"\(edit.loops)")
            }
        }
    }

    private func resetFraming() {
        var clean=FilmSettings()
        clean.choose(edit.motion)
        edit.field=clean.field
        edit.start=clean.start
        edit.tilt=clean.tilt
        edit.zoom=1
        edit.framing = .zero
        position=0
        playing=false
        move=false
    }

    private var cameraSettings:some View {
        VStack(spacing:10) {
            if edit.motion != .path {
                if edit.motion == .arc {
                    number("Bogen",$edit.sweep,5...355)
                }
                HStack {
                    Text("Startansicht").font(.subheadline.weight(.medium))
                    Spacer()
                    Button("Zum Start",systemImage:"backward.end") {playing=false;position=0}
                        .font(.subheadline)
                }
                number("Richtung",$edit.start,-360...360)
                number("Neigung",$edit.tilt,-87...87)
            }
            number("Bildwinkel",$edit.field,25...110)
            number("Zoom",$edit.zoom,0.35...5,step:0.05,unit:"×",precision:2)
            Toggle("Rückwärts",isOn:$edit.reverse)
            if edit.motion == .arc || edit.motion == .path {Toggle("Hin und zurück",isOn:$edit.returnTrip)}
            Toggle("Zoom-Puls",isOn:$edit.bounce)
        }
    }

    private var lookSettings:some View {
        VStack(spacing:12) {
            ColorPicker("Hintergrund",selection:Binding(
                get:{Color(.sRGB,red:Double(edit.background.x),green:Double(edit.background.y),blue:Double(edit.background.z))},
                set:{color in
                    var r:CGFloat=0,g:CGFloat=0,b:CGFloat=0,a:CGFloat=1
                    if UIColor(color).getRed(&r,green:&g,blue:&b,alpha:&a) {
                        edit.background=V(Float(min(1,max(0,r))),Float(min(1,max(0,g))),Float(min(1,max(0,b))))
                    }
                }),supportsOpacity:false)
            Toggle("Normalen einblenden",isOn:$edit.normalFade)
            Toggle("RaumScan-Wasserzeichen",isOn:$edit.stamp)
        }
    }

    private var scrolling:some View {
        ScrollView {
            VStack(spacing:16) {
                if edit.motion == .path {routeControls}
                if ready {
                    if edit.motion != .path {
                        CameraControls(edit:$edit,move:$move,reset:resetFraming)
                    }
                    formatSettings
                    Divider()
                    cameraSettings
                    if edit.motion == .path {
                        Button("Zoom und Bildwinkel zurücksetzen",action:resetFraming).font(.footnote)
                    }
                    Divider()
                    lookSettings
                }
            }.padding(.horizontal,2).padding(.bottom,10)
        }.scrollBounceBehavior(.basedOnSize)
    }

    private func export() {
        guard !running,ready,let scene,let plan,let model=available else {return}
        playing=false
        error=nil
        let key=UUID()
        generation=key
        progress=0
        operation=Task { @MainActor in
            defer {if generation==key {operation=nil;progress=nil}}
            do {
                let worker=Task.detached(priority:.userInitiated) { () throws -> URL in
                    try Task.checkCancellation()
                    let size=plan.edit.size
                    let writer=try FilmScene(model:model,width:size.width,height:size.height,sharing:scene)
                    return try await Turntable.write(scene:writer,frames:plan.edit.frames,view:nil,film:plan) { fraction in
                        Task { @MainActor in
                            if generation==key,let old=progress {progress=max(old,fraction)}
                        }
                    }
                }
                let url=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at:url)
                    return
                }
                completed=url
                share=SharedFile(url:url)
            } catch is CancellationError {}
            catch {if !Task.isCancelled {self.error=error.localizedDescription}}
        }
    }

    @ViewBuilder private var footer:some View {
        if let progress {
            HStack(spacing:14) {
                ProgressView(value:progress) {
                    Text("MP4 · \(Int(progress*100)) %").monospacedDigit()
                }
                Button("Abbrechen"){operation?.cancel()}.buttonStyle(.bordered)
            }.padding().background(.bar)
        } else if ready && scene != nil {
            VStack(spacing:8) {
                Text("\(edit.size.width) × \(edit.size.height) · 30 fps · ca. \(edit.estimatedBytes/1_000_000) MB")
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                Button(action:export) {
                    Label("MP4 exportieren",systemImage:"square.and.arrow.up").frame(maxWidth:.infinity)
                }.primaryControl().controlSize(.large)
            }.padding(.horizontal).padding(.vertical,8).background(.bar)
        }
    }

    private func screen(_ plan:FilmPlan,_ scene:FilmScene) -> some View {
        GeometryReader { geo in
            VStack(spacing:8) {
                if scene.renderer.width==edit.shape.previewSize.width && scene.renderer.height==edit.shape.previewSize.height {
                    FilmCanvas(scene:scene,plan:plan,position:position,edit:$edit,move:move,touched:{playing=false},
                               failed:{playing=false;error=ModelError.interrupted.localizedDescription})
                        .frame(maxWidth:.infinity,maxHeight:max(106,geo.size.height*0.43))
                        .overlay(alignment:.topTrailing) {
                            if !playing && ready {
                                Button {
                                    position=0
                                    playing=true
                                } label:{Image(systemName:"arrow.counterclockwise").frame(width:40,height:40)
                                        .foregroundStyle(.white).background(.black.opacity(0.65),in:Circle())}
                                    .accessibilityLabel("Vom Anfang abspielen").padding(6)
                            }
                        }
                } else {
                    ProgressView().frame(maxWidth:.infinity,maxHeight:max(106,geo.size.height*0.43))
                }
                transport
                Picker("Bewegung",selection:mode) {
                    ForEach(FilmMotion.allCases,id:\.self) {Text($0.rawValue).tag($0)}
                }.pickerStyle(.segmented)
                scrolling
            }.padding(.horizontal,15)
        }.disabled(running)
    }

    var body:some View {
        NavigationStack {
            Group {
                if let plan,let scene {
                    screen(plan,scene)
                } else if let error {
                    ContentUnavailableView {
                        Label("Vorschau fehlt",systemImage:"film")
                    } description:{Text(error)}
                    actions:{Button("Erneut versuchen"){retry+=1}}
                } else {ProgressView("Vorschau wird vorbereitet …")}
            }
            .navigationTitle("Filmstudio").navigationBarTitleDisplayMode(.inline)
            .toolbar {ToolbarItem(placement:.topBarLeading){Button("Fertig"){dismiss()}.disabled(running)}}
            .safeAreaInset(edge:.bottom,spacing:0) {footer}
            .task(id:String(retry)+edit.shape.rawValue) {await prepare()}
            .task(id:playing) {await play()}
            .onChange(of:phase) {_,value in
                if value != .active {playing=false}
                if value == .background && running {operation?.cancel();error=ModelError.interrupted.localizedDescription}
            }
            .onDisappear {playing=false;operation?.cancel()}
            .sheet(item:$share,onDismiss:{
                if let completed {try? FileManager.default.removeItem(at:completed)}
                completed=nil
            }) {Share(url:$0.url)}
            .fullScreenCover(isPresented:$recorder) {
                if let plan,let scene {
                    FilmRecording(plan:plan,scene:scene,limit:remaining,name:"Fahrt \(routes.count+1)") { route in
                        try store(routes+[route])
                        select(route)
                        edit.duration=min(60,max(2,Int((Double(route.samples.count-1)/8).rounded())))
                    }
                }
            }
            .alert("Filmstudio",isPresented:Binding(get:{error != nil && scene != nil},set:{if !$0 {error=nil}})) {
                Button("OK"){error=nil}
            } message:{Text(error ?? "")}
            .confirmationDialog("„\(currentRoute?.name ?? "Fahrt")“ löschen?",isPresented:$confirmRemoval,titleVisibility:.visible) {
                Button("Pfad löschen",role:.destructive,action:removeRoute)
            }
            .interactiveDismissDisabled(running)
        }
    }
}
