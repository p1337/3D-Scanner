import SwiftUI

/// A path is a track of virtual camera poses. It never writes to the
/// measured image list or changes the existing scanner trajectory.
struct FilmRecording:View {
    let source:FilmPlan
    let scene:FilmScene
    let limit:Int
    let save:(SavedFlight)throws->Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var edit:FilmSettings
    @State private var name:String
    @State private var move=false
    @State private var recording=false
    @State private var samples:[ScanAxes]=[]
    @State private var lenses:[Float]=[]
    @State private var error:String?
    @State private var walking=CGSize.zero

    init(plan:FilmPlan,scene:FilmScene,limit:Int,name:String,save:@escaping(SavedFlight)throws->Void) {
        self.source=plan
        self.scene=scene
        self.limit=min(limit,480)
        self.save=save
        _name=State(initialValue:name)
        var options=plan.edit
        options.choose(.orbit)
        options.field=plan.edit.field
        options.normalFade=false
        options.stamp=false
        _edit=State(initialValue:options)
    }
    private var plan:FilmPlan {
        FilmPlan(edit:edit,bounds:source.bounds,pitch:source.pitch,origin:source.origin)
    }
    private var pose:ScanAxes {plan.sample(0).camera.attitude}
    private var lens:Float {edit.motion == .panorama ? edit.zoom:1}
    private func append() {samples.append(pose);lenses.append(lens)}
    private var title:String {name.trimmingCharacters(in:.whitespacesAndNewlines)}
    private var fresh:Bool {samples.isEmpty && !recording}
    private var seconds:Double {Double(max(0,samples.count-1))/8}
    private func start() {
        error=nil
        samples=[pose]
        lenses=[lens]
        recording=true
    }
    private func stop() {
        recording=false
        walking = .zero
        if samples.count<limit && (samples.last != pose || lenses.last != lens) {append()}
        guard let first=samples.first,samples.contains(where:{item in
            let diff=item.origin-first.origin
            return (diff*diff).sum()>1e-10 || (item.back*first.back).sum()<0.99999
        }) || lenses.contains(where:{$0 != lenses.first}) else {
            error=FlightError.unchanged.localizedDescription;samples=[];lenses=[];return
        }
        error=nil
    }
    private func tick() async {
        guard recording else {return}
        let clock=ContinuousClock()
        var next=clock.now
        while recording,!Task.isCancelled {
            next+=Duration.milliseconds(125)
            do {try await clock.sleep(until:next)} catch {return}
            guard recording else {return}
            if edit.motion == .panorama && walking != .zero {
                let x=Float(walking.width),z=Float(walking.height)
                let delta=(pose.right*x+pose.back*z)*(0.011*plan.diagonal)
                for j in 0..<3 {
                    let step=delta[j]/max(0.001,plan.span[j])
                    edit.framing[j]=min(0.85,max(-0.85,edit.framing[j]+step))
                }
            }
            if samples.count<limit {append()}
            if samples.count>=limit {stop();return}
        }
    }

    private var joystick:some View {
        ZStack {
            Circle().fill(.white.opacity(0.11))
            Image(systemName:"arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size:45,weight:.thin)).foregroundStyle(.secondary)
            Circle().fill(Color.accentColor).frame(width:24,height:24)
                .offset(x:walking.width*29,y:walking.height*29)
        }.frame(width:86,height:86).contentShape(Circle())
        .gesture(DragGesture(minimumDistance:0).onChanged {e in
            let x=e.location.x-43,y=e.location.y-43,r=max(29,hypot(x,y))
            walking=CGSize(width:x/r,height:y/r)
        }.onEnded {_ in walking = .zero})
        .accessibilityLabel("Gehen")
    }

    private var controls:some View {
        VStack(spacing:8) {
            if let error {Text(error).font(.footnote).foregroundStyle(.orange)}
            if fresh || recording {
                CameraControls(edit:$edit,move:$move,reset:{
                    let motion=edit.motion
                    edit.choose(motion)
                    edit.field=source.edit.field
                })
                if fresh {
                    Picker("Kamerastand",selection:Binding(get:{edit.motion},set:{mode in
                        edit.choose(mode);edit.field=source.edit.field
                    })) {
                        Text("Umkreisen").tag(FilmMotion.orbit)
                        Text("Im Raum").tag(FilmMotion.panorama)
                    }.pickerStyle(.segmented)
                }
                HStack(spacing:12) {
                    if recording && edit.motion == .panorama {
                        joystick
                    } else {
                        Text(recording ? "Kamera bewegen":"Startansicht wählen")
                            .font(.footnote.weight(.medium)).frame(maxWidth:.infinity)
                    }
                    Button {
                        if recording {stop()} else {start()}
                    } label:{
                        ZStack {
                            Circle().strokeBorder(.white,lineWidth:3)
                            if recording {RoundedRectangle(cornerRadius:6).fill(.red).frame(width:28,height:28)}
                            else {Circle().fill(.red).padding(6)}
                        }.frame(width:65,height:65)
                    }.accessibilityLabel(recording ? "Pfad beenden":"Pfad aufnehmen")
                    Text(String(format:"%.1f / %.0f s",seconds,Double(limit)/8))
                        .monospacedDigit().font(.footnote).frame(maxWidth:.infinity)
                }.frame(minHeight:89)
            } else {
                TextField("Name",text:$name).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Name der Kamerafahrt")
                HStack {
                    Button("Neu aufnehmen") {samples.removeAll();lenses.removeAll();error=nil}
                    Spacer()
                    Button("Pfad sichern") {
                        do {try save(SavedFlight(name:title,samples:samples,lens:lenses));dismiss()}
                        catch {self.error=error.localizedDescription}
                    }.primaryControl().disabled(title.isEmpty || title.utf8.count>128)
                }
            }
        }
    }

    var body:some View {
        NavigationStack {
            VStack(spacing:8) {
                FilmCanvas(scene:scene,plan:plan,position:0,edit:$edit,move:move,touched:{},failed:{
                    recording=false;error=ModelError.movie.localizedDescription
                }).frame(maxWidth:.infinity,maxHeight:.infinity)
                    .allowsHitTesting(fresh || recording)
                if recording {ProgressView(value:Double(samples.count)/Double(max(1,limit))).tint(.red)}
                controls
            }.padding(.horizontal).padding(.bottom,8)
                .navigationTitle(recording ? "Aufnahme":"Eigene Fahrt").navigationBarTitleDisplayMode(.inline)
                .toolbar {ToolbarItem(placement:.cancellationAction) {Button("Abbrechen"){dismiss()}}}
                .task(id:recording){await tick()}
                .onChange(of:phase) {_,value in if recording && value != .active {stop()}}
                .interactiveDismissDisabled(recording || !samples.isEmpty)
        }
    }
}
