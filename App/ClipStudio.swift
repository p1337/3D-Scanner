import SwiftUI

private struct MetricStrip:View {
    @Binding var value:Float
    var range:ClosedRange<Float>
    var title:String
    @State private var anchor:Float?
    private var span:Float {max(0.0001,range.upperBound-range.lowerBound)}
    private var step:Float {
        let scale=powf(10,floorf(log10f(span/45)))
        let ratio=span/(45*scale)
        return max(0.001,scale*(ratio<1.6 ? 1:ratio<3.6 ? 2:5))
    }
    private func set(_ input:Float) {
        value=min(range.upperBound,max(range.lowerBound,(input*1000).rounded()/1000))
    }
    private var formatted:String {String(format:"%.0f mm",value*1000)}
    var body:some View {
        VStack(spacing:4) {
            HStack {
                Button {set(value-0.001)} label:{Image(systemName:"minus").frame(width:40,height:38)}
                    .accessibilityLabel("Einen Millimeter weniger")
                Spacer()
                Text(title).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                Text(formatted).font(.headline.monospacedDigit())
                Spacer()
                Button {set(value+0.001)} label:{Image(systemName:"plus").frame(width:40,height:38)}
                    .accessibilityLabel("Einen Millimeter mehr")
            }
            GeometryReader { geo in
                let pixels=Float(geo.size.width)/max(span,step*20)
                Canvas {ctx,size in
                    let center=Float(size.width)/2
                    let index=Int(round(value/step))
                    let radius=Int(center/(pixels*step))+2
                    for k in index-radius...index+radius {
                        let m=Float(k)*step
                        let x=CGFloat(center+(m-value)*pixels)
                        let active=range.contains(m)
                        let long=k%10==0
                        let height:CGFloat=long ? 15:k%5==0 ? 11:6
                        ctx.fill(Path(CGRect(x:x,y:6,width:1,height:height)),with:.color(.white.opacity(active ? 0.8:0.14)))
                        if long {
                            let text=Text(String(format:"%.0f",m*1000)).font(.caption2.monospacedDigit())
                                .foregroundColor(.white.opacity(active ? 0.8:0.28))
                            ctx.draw(text,at:CGPoint(x:x,y:32))
                        }
                    }
                    ctx.fill(Path(CGRect(x:size.width/2-1.25,y:0,width:2.5,height:23)),with:.color(Color.accentColor))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged {e in
                    if anchor==nil {anchor=value}
                    set((anchor ?? value)-Float(e.translation.width)/pixels)
                }.onEnded {_ in anchor=nil})
                .accessibilityElement(children:.ignore).accessibilityLabel(title).accessibilityValue(formatted)
                .accessibilityAdjustableAction {direction in
                    set(value+(direction == .increment ? step: -step))
                }
            }.frame(height:44).clipped()
        }
        .background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:13))
    }
}

struct ClipStudio:View {
    @Binding var project:Project
    @EnvironmentObject private var storage:Storage
    @Environment(\.dismiss) private var dismiss
    let didSave:()->Void
    @State private var selection:CloudSelection
    @State private var region:ClipRegion
    @State private var angle=ViewAngle.free
    @State private var grid=true
    @State private var throughWalls=true
    @State private var painting=true
    @State private var paintThrough=false
    @State private var radius:Float=25
    @State private var busy=false
    @State private var message=""
    @State private var discard=false
    @State private var kept:Int?

    init(project:Binding<Project>,points:[Point],didSave:@escaping()->Void) {
        _project=project
        _selection=State(initialValue:CloudSelection(points))
        let bounds=project.wrappedValue.crop
        var region=ClipRegion(bounds)
        #if targetEnvironment(simulator) && DEBUG
        if Fixture.mode=="box" {
            region.side = .east
            region.value=region.low.x+0.71*(region.high.x-region.low.x)
        } else if Fixture.mode=="ball" {
            region.kind = .sphere
            region.radius*=0.83
        } else if Fixture.mode=="plane" {region.kind = .plane;_angle=State(initialValue:.front)}
        else if Fixture.mode=="brush" {region.kind = .brush;_angle=State(initialValue:.top)}
        #endif
        _region=State(initialValue:region)
        self.didSave=didSave
    }
    private struct PreviewKey:Equatable {
        let area:ClipRegion
        let revision:UUID
    }
    private var pitch:Float {project.voxelSize ?? 0.01}
    private var pending:Bool {region.kind != .brush && (kept == nil || kept != selection.displayed.count)}
    private var modified:Bool {selection.removed>0 || pending}
    private var brush:Bool {region.kind == .brush}

    private func change(_ t:ClipKind) {
        let next=ClipRegion(project.crop,kind:t)
        if region != next {kept=nil;region=next}
        message=""
    }
    private func adjust(_ value:Float) {
        let span=region.limits(project.crop)
        region.value=max(span.lowerBound,min(span.upperBound,value))
        message=""
    }
    private func count() async {
        let area=region,points=selection.displayed
        if brush {kept=points.count;return}
        kept=nil
        do {
            try await Task.sleep(nanoseconds:65_000_000)
            let worker=Task.detached(priority:.userInitiated) { () throws -> Int in
                let mask=try area.classify(points)
                return mask.reduce(0,{$0+Int($1)})
            }
            let count=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
            if !Task.isCancelled && area==region {kept=count}
        } catch {return}
    }

    private func tap(_ hit:V,_ ray:V) {
        guard !busy else {return}
        message=""
        switch region.kind {
        case .sphere:
            region.center=ClipRegion.local(hit)
            region.clamp(project.crop)
        case .box:adjust(ClipRegion.local(hit)[region.side.axis])
        case .plane:
            let points=selection.displayed,p=pitch,b=project.crop,area=region
            busy=true
            Task { @MainActor in
                defer {busy=false}
                do {
                    region=try await Task.detached(priority:.userInitiated) {
                        var next=area
                        try next.fit(points,at:hit,ray:ray,pitch:p,bounds:b)
                        return next
                    }.value
                    message="Ebene an Fläche angepasst"
                } catch {message="Keine durchgehende Fläche. Etwas weiter von der Kante tippen."}
            }
        case .brush:break
        }
    }

    private func apply(_ stroke:BrushStroke?=nil,save:Bool=false) {
        guard !busy else {return}
        let current=selection,area=region,source=project
        busy=true
        message=""
        Task { @MainActor in
            defer {busy=false}
            do {
                let (next,result)=try await Task.detached(priority:.userInitiated) { () throws -> (CloudSelection,Project?) in
                    var candidate=current
                    if let stroke {
                        try candidate.applyMask(stroke.classify(current.displayed))
                    } else if area.kind != .brush {
                        let active=try area.classify(current.displayed)
                        if !save || active.contains(0) {try candidate.applyMask(active)}
                    }
                    if save {return (candidate,try candidate.save(source))}
                    return (candidate,nil)
                }.value
                if let result {
                    didSave()
                    project=result
                    if storage.automatic {storage.backup(result)}
                    dismiss()
                } else {
                    selection=next
                    if stroke==nil {change(.box)}
                    else {kept=next.displayed.count}
                }
            } catch {message=error.localizedDescription}
        }
    }
    private func undo(_ redo:Bool) {
        guard !busy else {return}
        busy=true
        let current=selection
        Task { @MainActor in
            selection=await Task.detached(priority:.userInitiated) {
                var copy=current
                if redo {copy.redo()} else {copy.undo()}
                return copy
            }.value
            change(brush ? .brush:.box)
            kept=selection.displayed.count
            busy=false
        }
    }

    private var interaction:ClipInteraction {
        ClipInteraction(region:region,radius:radius,brushEnabled:painting && !busy,through:paintThrough,
                        adjust:adjust,stroke:{apply($0)})
    }
    private var hint:String {
        if !message.isEmpty {return message}
        if kept==0 {return "Alles außerhalb der Auswahl"}
        switch region.kind {
        case .box:return "Weißen Griff ziehen oder Fläche antippen"
        case .plane:return "Ebene wählen oder Fläche antippen"
        case .sphere:return "Für den Mittelpunkt aufs Modell tippen"
        case .brush:return painting ? "Mit dem Finger malen":"Ansicht mit den Fingern bewegen"
        }
    }

    private var viewport:some View {
        Viewer(points:selection.displayed,bounds:project.crop,model:nil,measurement:$message,voxel:pitch,
               onReference:tap,selectionID:selection.revision,angle:angle,fitView:true,
               hideBacks:throughWalls,showGrid:grid,clip:interaction)
            .id(angle)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .clipShape(RoundedRectangle(cornerRadius:18))
            .overlay(alignment:.top) {
                HStack {
                    Text((kept ?? selection.displayed.count).formatted()+" Punkte").monospacedDigit()
                        .font(.caption.weight(.medium)).padding(.horizontal,11).frame(height:39)
                        .background(.black.opacity(0.72),in:Capsule())
                    Spacer()
                    Menu {
                        Picker("Ansicht",selection:$angle) {
                            ForEach(ViewAngle.allCases,id:\.self) {Text($0.rawValue).tag($0)}
                        }
                        Toggle("Raster und Achsen",isOn:$grid)
                        Toggle("Durchblick",isOn:$throughWalls)
                        if !brush {Toggle("Entfernte Punkte gelb zeigen",isOn:$region.ghost)}
                    } label:{
                        Label(angle.rawValue,systemImage:angle.symbol)
                            .font(.caption.weight(.medium)).padding(.horizontal,11).frame(height:39)
                            .background(.black.opacity(0.72),in:Capsule())
                    }
                }.padding(8)
            }
            .overlay(alignment:.bottom) {
                Text(hint).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
                    .padding(.horizontal,13).padding(.vertical,8).background(.black.opacity(0.75),in:Capsule())
                    .padding(8).allowsHitTesting(false)
            }
    }

    private var planeAxis:Int {
        for i in 0..<3 where region.normal[i]>0.99999 {return i}
        return 3
    }
    private var chooseHalf:Binding<Bool> {
        Binding(get:{region.inverted},set:{region.inverted=$0;message=""})
    }
    private var details:some View {
        VStack(spacing:8) {
            if brush {
                HStack {
                    Picker("Pinsel",selection:$painting) {
                        Text("Malen").tag(true)
                        Text("Ansicht").tag(false)
                    }.pickerStyle(.segmented)
                    Picker("Aktion",selection:chooseHalf) {
                        Text("Löschen").tag(false)
                        Text("Behalten").tag(true)
                    }.pickerStyle(.segmented)
                }
                HStack {
                    Image(systemName:"paintbrush.pointed")
                    Slider(value:$radius,in:5...82,step:1).accessibilityLabel("Pinselradius")
                    Text("\(Int(radius)) pt").font(.footnote.monospacedDigit())
                }
                Toggle("Durch alle Schichten",isOn:$paintThrough).font(.subheadline)
            } else {
                if region.kind == .box {
                    Picker("Boxseite",selection:$region.side) {
                        ForEach(ClipSide.allCases,id:\.self) {Text($0.name).tag($0)}
                    }.pickerStyle(.segmented)
                } else if region.kind == .plane {
                    Picker("Schnittachse",selection:Binding(get:{planeAxis},set:{i in
                        guard (0..<3).contains(i) else {return}
                        region.normal = .zero
                        region.normal[i]=1
                        region.center=ClipRegion.local(project.crop.center)
                        region.level=region.center[i]
                        message=""
                    })) {
                        Text("X").tag(0)
                        Text("Y").tag(1)
                        Text("Z").tag(2)
                        if planeAxis==3 {Text("Fläche").tag(3)}
                    }.pickerStyle(.segmented)
                } else {
                    Button("In Modellmitte",systemImage:"scope"){
                        region.center=ClipRegion.local(project.crop.center)
                        region.clamp(project.crop)
                    }.font(.subheadline).frame(minHeight:32)
                }
                MetricStrip(value:Binding(get:{region.value},set:adjust),range:region.limits(project.crop),
                            title:region.kind == .box ? region.side.name : region.kind == .plane ? "Abstand":"Radius")
                HStack {
                    Picker("Behalten",selection:chooseHalf) {
                        Text(region.kind == .plane ? "Plus":"Innen").tag(false)
                        Text(region.kind == .plane ? "Minus":"Außen").tag(true)
                    }.pickerStyle(.segmented)
                    Button {region.ghost.toggle()} label:{
                        Image(systemName:region.ghost ? "eye.fill":"eye.slash")
                            .frame(width:40,height:38)
                    }.accessibilityLabel("Entfernte Punkte gelb zeigen")
                    Button("Anwenden"){apply()}.buttonStyle(.bordered)
                        .disabled(!pending || kept==nil || kept==0)
                }
            }
        }
    }

    var body:some View {
        NavigationStack {
            VStack(spacing:9) {
                viewport
                Picker("Form",selection:Binding(get:{region.kind},set:change)) {
                    ForEach(ClipKind.allCases,id:\.self) {Text($0.rawValue).tag($0)}
                }.pickerStyle(.segmented)
                details
                HStack {
                    Button {undo(false)} label:{Image(systemName:"arrow.uturn.backward").frame(width:40,height:42)}
                        .disabled(!selection.canUndo).accessibilityLabel("Rückgängig")
                    Button {undo(true)} label:{Image(systemName:"arrow.uturn.forward").frame(width:40,height:42)}
                        .disabled(!selection.canRedo).accessibilityLabel("Wiederholen")
                    Button {apply(save:true)} label:{
                        Label("Als Kopie sichern",systemImage:"plus.square.on.square")
                            .lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth:.infinity)
                    }.primaryControl().controlSize(.large).disabled(!modified || kept==nil || kept==0)
                }
            }.padding(.horizontal,14).padding(.bottom,9)
                .task(id:PreviewKey(area:region,revision:selection.revision)){await count()}
                .navigationTitle("Zuschneiden").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) {
                        Button("Schließen"){if modified {discard=true} else {dismiss()}}.disabled(busy)
                    }
                    ToolbarItem(placement:.topBarTrailing) {
                        Button {change(region.kind)} label:{Image(systemName:"arrow.counterclockwise")}
                            .accessibilityLabel("Form zurücksetzen").disabled(busy || brush)
                    }
                }.disabled(busy)
                .overlay {if busy {ProgressView().padding(20).background(.regularMaterial,in:Circle())}}
                .confirmationDialog("Zuschnitt verwerfen?",isPresented:$discard,titleVisibility:.visible) {
                    Button("Verwerfen",role:.destructive){dismiss()}
                }
        }.interactiveDismissDisabled(busy || modified)
    }
}
