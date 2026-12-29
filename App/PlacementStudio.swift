import SwiftUI
import simd

/// Rigid transform and uniform scale. A camera reset is explicit so small
/// changes are visible against a stationary grid while dragging.
struct PlacementStudio:View {
    @Binding var project:Project
    let points:[Point]
    let model:ScanModel?
    let didSave:()->Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scanPalette) private var palette
    @EnvironmentObject private var storage:Storage
    private enum Adjustment:String,CaseIterable {case position="Position",rotation="Drehung",size="Größe"}
    @State private var mode=Adjustment.position
    @State private var axis=2
    @State private var input=Placement()
    @State private var origin=false
    @State private var history=[Placement]()
    @State private var dragging:Placement?
    @State private var angle=ViewAngle.free
    @State private var key=0
    @State private var grid=true
    @State private var busy=false
    @State private var ask=false
    @State private var number=""
    @State private var entering=false
    @State private var issue:String?
    @State private var didSetup=false

    private var edit:Placement {
        var current=input
        current.pivot=origin ? .zero:project.crop.center
        return current
    }
    private var unit:String {
        switch mode {case .position:return "mm";case .rotation:return "°";case .size:return "%"}
    }
    private var label:String {mode.rawValue+(mode == .size ? "":" "+"XYZ".map(String.init)[axis])}
    private var value:Double {
        switch mode {
        case .position:return Double(input.shift[axis])*1000
        case .rotation:return Double(input.turns[axis])
        case .size:return Double(input.factor)*100
        }
    }
    private var minimumScale:Double {
        max(1,1/Double(project.scaleFromSensor ?? 1))
    }
    private var maximumScale:Double {
        min(10000,10000/Double(project.scaleFromSensor ?? 1))
    }
    private var validRange:ClosedRange<Double> {
        switch mode {
        case .position:return -9_999_000...9_999_000
        case .rotation:return -360...360
        case .size:return minimumScale...maximumScale
        }
    }
    private var sliderRange:ClosedRange<Double> {
        switch mode {
        case .position:
            let size=project.crop.high-project.crop.low
            let previous=(dragging ?? input).shift[axis]
            let span=max(50,Double(simd_length(size))*400,abs(Double(previous))*1000)
            return -span...span
        case .rotation:return abs((dragging ?? input).turns[axis])>180 ? -360...360:-180...180
        case .size:return log10(minimumScale)...log10(maximumScale)
        }
    }
    private func display(_ x:Double)->String {
        x.formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
    }
    private func remember(_ old:Placement) {
        guard old != input else {return}
        history.append(old)
        if history.count>40 {history.removeFirst()}
    }
    private func set(_ v:Double,continuous:Bool=false) {
        guard v.isFinite else {return}
        let limited=min(validRange.upperBound,max(validRange.lowerBound,v))
        let old=input
        switch mode {
        case .position:input.shift[axis]=Float(limited/1000)
        case .rotation:input.turns[axis]=Float(limited)
        case .size:input.factor=Float(limited/100)
        }
        if !continuous {remember(old)}
    }
    private func snap(center:Bool,ground:Bool) {
        let start=edit,data=points
        busy=true
        Task { @MainActor in
            defer {busy=false}
            do {
                let output=try await Task.detached(priority:.userInitiated) {
                    try start.aligned(data,center:center,ground:ground)
                }.value
                let before=input
                input.shift=output.shift
                remember(before)
                key+=1
            } catch {issue=error.localizedDescription}
        }
    }
    private var missing:Int {
        let records=project.sections ?? []
        return records.count-edit.sections(records).count
    }
    private func save() {
        let state=edit,source=project,data=points
        guard state.valid,!busy else {return}
        busy=true
        Task { @MainActor in
            defer {busy=false}
            do {
                let copy=try await Task.detached(priority:.userInitiated) {
                    try source.placed(state,points:data)
                }.value
                didSave()
                project=copy
                if storage.automatic {storage.backup(copy)}
                dismiss()
            } catch {issue=error.localizedDescription}
        }
    }

    private var preview:some View {
        Viewer(points:points,bounds:project.crop,model:model,measurement:.constant(""),
               voxel:project.voxelSize ?? 0.01,angle:angle,fitView:true,hideBacks:false,
               showGrid:grid,gridAxes:true,placement:edit,frameRequest:key)
            .id(angle)
            .clipShape(RoundedRectangle(cornerRadius:20))
            .overlay(alignment:.topLeading) {
                Menu {
                    Picker("Ansicht",selection:$angle) {
                        ForEach(ViewAngle.allCases,id:\.self) {Label($0.rawValue,systemImage:$0.symbol).tag($0)}
                    }
                    Toggle("Bodenraster",isOn:$grid)
                    Toggle("Um Ursprung drehen und skalieren",isOn:$origin)
                } label:{
                    Label(angle.rawValue,systemImage:angle.symbol)
                        .font(.caption.weight(.medium)).padding(.horizontal,12)
                        .frame(minHeight:44).background(.black.opacity(0.7),in:Capsule())
                }.padding(9)
            }
            .overlay(alignment:.topTrailing) {
                Button {key+=1} label:{
                    Image(systemName:"viewfinder").frame(width:44,height:44)
                        .background(.black.opacity(0.7),in:Circle())
                }.accessibilityLabel("Ganzes Modell zeigen").padding(9)
            }
    }
    private var slider:some View {
        let limits=sliderRange
        let live=Binding<Double>(get:{
            min(limits.upperBound,max(limits.lowerBound,mode == .size ? log10(value):value))
        },set:{v in
            if dragging==nil {dragging=input}
            let x=mode == .size ? pow(10,v):v
            set((x*10).rounded()/10,continuous:true)
        })
        return HStack(spacing:4) {
            Button {set(value-(mode == .rotation ? 0.5:1))} label:{
                Image(systemName:"minus").frame(width:44,height:44).contentShape(Rectangle())
            }.accessibilityLabel("Verringern")
            Slider(value:live,in:limits,onEditingChanged:{engaged in
                if engaged {if dragging==nil {dragging=input}}
                else if let start=dragging {remember(start);dragging=nil}
            }).accessibilityLabel(label).accessibilityValue(display(value)+" "+unit)
            Button {set(value+(mode == .rotation ? 0.5:1))} label:{
                Image(systemName:"plus").frame(width:44,height:44).contentShape(Rectangle())
            }.accessibilityLabel("Erhöhen")
        }
    }
    private var controls:some View {
        VStack(spacing:7) {
            HStack(spacing:8) {
                Button {snap(center:true,ground:false)} label:{
                    Label("XY zentrieren",systemImage:"scope")
                        .frame(maxWidth:.infinity,minHeight:44).background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:14))
                }
                Button {snap(center:false,ground:true)} label:{
                    Label("Auf Z = 0",systemImage:"arrow.down.to.line")
                        .frame(maxWidth:.infinity,minHeight:44).background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:14))
                }
            }.font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
            Picker("Bearbeitung",selection:$mode) {
                ForEach(Adjustment.allCases,id:\.self) {Text($0.rawValue).tag($0)}
            }.pickerStyle(.segmented)
            HStack {
                if mode != .size {
                    Picker("Achse",selection:$axis) {
                        Text("X").tag(0);Text("Y").tag(1);Text("Z").tag(2)
                    }.pickerStyle(.segmented)
                } else {
                    Text("Gleichmäßig").font(.subheadline)
                    Spacer()
                }
                Button {
                    number=display(value)
                    entering=true
                } label:{
                    HStack(spacing:6) {
                        Text(display(value)+" "+unit).monospacedDigit()
                        Image(systemName:"pencil").font(.caption)
                    }.font(.subheadline.weight(.semibold))
                     .lineLimit(1).minimumScaleFactor(0.68).frame(minWidth:106,minHeight:44)
                }.accessibilityLabel(label+" eingeben").accessibilityValue(display(value)+" "+unit)
            }
            slider
            Button {
                if missing>0 || points.count != project.count {ask=true} else {save()}
            } label:{
                Label("Als Kopie sichern",systemImage:"square.on.square")
                    .font(.headline).frame(maxWidth:.infinity,minHeight:52)
                    .foregroundStyle(.white).background(palette.fill,in:RoundedRectangle(cornerRadius:17))
            }.disabled(!edit.changed || !edit.valid).opacity(edit.changed && edit.valid ? 1:0.5)
        }
    }
    var body:some View {
        NavigationStack {
            VStack(spacing:10) {
                preview.frame(maxWidth:.infinity,maxHeight:.infinity)
                controls
            }.padding(.horizontal,14).padding(.bottom,10)
            .disabled(busy)
            .overlay {if busy {ProgressView().padding(22).background(.regularMaterial,in:Circle())}}
            .navigationTitle("Transformieren").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {Button("Schließen"){dismiss()}.disabled(busy)}
                ToolbarItemGroup(placement:.topBarTrailing) {
                    Button {if let old=history.popLast(){input=old;key+=1}} label:{Image(systemName:"arrow.uturn.backward")}
                        .accessibilityLabel("Rückgängig").disabled(busy || history.isEmpty)
                    Button {let old=input;input=Placement();remember(old);key+=1} label:{Image(systemName:"arrow.counterclockwise")}
                        .accessibilityLabel("Werte zurücksetzen").disabled(busy || !input.changed)
                }
            }
            .alert(label+" in "+unit,isPresented:$entering) {
                TextField("Wert",text:$number).keyboardType(.numbersAndPunctuation)
                Button("Abbrechen",role:.cancel){}
                Button("Übernehmen") {
                    let cleaned=number.trimmingCharacters(in:.whitespacesAndNewlines)
                        .replacingOccurrences(of:",",with:".").replacingOccurrences(of:"−",with:"-")
                    if let proposed=Double(cleaned),validRange.contains(proposed),proposed.isFinite {
                        set(proposed)
                        key+=1
                    } else {issue="Zulässig sind \(display(validRange.lowerBound)) bis \(display(validRange.upperBound)) \(unit)."}
                }
            }
            .alert("Transformieren",isPresented:Binding(get:{issue != nil},set:{if !$0 {issue=nil}})) {
                Button("OK") {}
            } message: {Text(issue ?? "")}
            .confirmationDialog("Sichtbare Punkte als Kopie sichern?",isPresented:$ask,titleVisibility:.visible) {
                Button("Kopie sichern") {save()}
                Button("Abbrechen",role:.cancel) {}
            } message:{
                Text(missing>0 ? "\(missing) Schnitte passen nicht mehr zu den Achsen. Sie bleiben im Original.":"Die Kopie übernimmt alle Fotos und Tiefenbilder. Das Original bleibt erhalten.")
            }
        }
        .interactiveDismissDisabled(busy)
        .onAppear {
            guard !didSetup else {return}
            didSetup=true
            #if targetEnvironment(simulator) && DEBUG
            if Fixture.mode=="placement" {input.turns.z=28;mode = .rotation}
            #endif
        }
    }
}
