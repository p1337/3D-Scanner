import SwiftUI

struct DeviationStudio: View {
    private let project:Project
    private let points:[Point]
    @Environment(\.dismiss) private var dismiss
    @State private var options = DeviationOptions()
    @State private var result:DeviationMap?
    @State private var raster:CGImage?
    @State private var picked:DeviationMap.Cell?
    @State private var missed = false
    @State private var scale = 0.05
    @State private var angle = ViewAngle.free
    @State private var info = ""
    @State private var fault = ""
    @State private var exporting = false
    @State private var exported:SharedFile?
    @State private var preview = false
    @State private var advanced = false
    @State private var exportError = ""

    init(project:Project,points:[Point],marks:[V] = []) {
        self.project=project
        self.points=points
        if marks.count>=3 {
            _options=State(initialValue:DeviationOptions(source:.marks,reference:.manual,marks:Array(marks.prefix(3))))
        }
    }

    private var allowed:[DeviationOptions.Reference] {
        options.source == .marks ? [.manual,.fit,.level,.vertical] : [.level,.fit]
    }

    private var needsMarks:Bool {options.source == .marks && options.marks.count != 3}
    private var sourceBar:some View {
        VStack(spacing:12) {
            Picker("Fläche",selection:Binding(get:{options.source},set:{ value in
                options.source=value
                options.reference=value == .marks ? .manual : .level
                info=""
            })) {
                ForEach(DeviationOptions.Source.allCases,id:\.self) { source in
                    Text(source.rawValue).tag(source)
                }
            }.pickerStyle(.segmented)
            if options.source == .marks { markTools }
            if !needsMarks {
                HStack {
                    Text("Bezug").font(.subheadline.weight(.semibold))
                    Spacer()
                    Picker("Bezug",selection:$options.reference) {
                        ForEach(allowed,id:\.self) { s in Text(s.rawValue).tag(s) }
                    }.labelsHidden().tint(Color.accentColor)
                }
            }
        }
    }

    private var markTools:some View {
        VStack(alignment:.leading,spacing:10) {
            if needsMarks {
                Text("Drei weit auseinanderliegende Punkte einer Wand oder Fläche antippen. Die Ansicht kannst du drehen und vergrößern.")
                    .font(.footnote).foregroundStyle(.secondary)
                Viewer(points:points,bounds:project.crop,model:nil,measurement:$info,voxel:project.voxelSize ?? 0.01,
                       references:options.marks,onReference:{ position,_ in
                           if options.marks.count<3 { options.marks.append(position); info="" }
                       },angle:angle,pointScale:1.35,closedChain:false,fitView:true)
                    .id(angle)
                    .frame(height:330).clipShape(RoundedRectangle(cornerRadius:18))
                if !info.isEmpty { Text(info).font(.footnote).foregroundStyle(.orange) }
            }
            HStack {
                Label("\(options.marks.count) / 3",systemImage:"scope").font(.subheadline.monospacedDigit())
                Spacer()
                if needsMarks {
                    Picker("Blick",selection:$angle) {
                        ForEach(ViewAngle.allCases,id:\.self){ a in Text(a.rawValue).tag(a) }
                    }.labelsHidden()
                }
                Button("Zurück",systemImage:"arrow.uturn.backward") {
                    if !options.marks.isEmpty {options.marks.removeLast()}
                }.labelStyle(.iconOnly).disabled(options.marks.isEmpty).frame(minWidth:42,minHeight:42)
                Button("Neu") {options.marks=[];info=""}.disabled(options.marks.isEmpty).frame(minWidth:44,minHeight:42)
            }
        }.buttonStyle(.borderless)
    }

    private func graph(_ map:DeviationMap,_ image:CGImage) -> some View {
        VStack(spacing:10) {
            GeometryReader { proxy in
                let size=map.fitted(in:proxy.size)
                ZStack(alignment:.topLeading) {
                    Image(decorative:image,scale:1).interpolation(.none).resizable().frame(width:size.width,height:size.height)
                    if let p=picked {
                        let x=CGFloat(p.key%map.width)+0.5
                        let y=CGFloat(map.height-1-p.key/map.width)+0.5
                        Circle().stroke(.black,lineWidth:4).frame(width:22,height:22)
                            .overlay(Circle().stroke(.white,lineWidth:2))
                            .position(x:x*size.width/CGFloat(map.width),y:y*size.height/CGFloat(map.height))
                    }
                }
                .frame(width:size.width,height:size.height).contentShape(Rectangle())
                .onTapGesture { location in
                    guard size.width>0,size.height>0 else {return}
                    picked=map.nearest(x:Double(location.x/size.width),y:Double(location.y/size.height))
                    missed=picked==nil
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .accessibilityElement(children:.ignore)
                .accessibilityLabel("Farbkarte mit \(map.cells.count) belegten Feldern. \(map.trendTitle) \(map.trend).")
            }.frame(height:min(336,max(132,350*CGFloat(map.height)/CGFloat(map.width))))
            HStack(spacing:8) {
                Text(DeviationMap.mm(-scale))
                LinearGradient(colors:[Color(red:58/255.0,green:111/255.0,blue:250/255.0),
                                       Color(red:66/255.0,green:222/255.0,blue:171/255.0),
                                       Color(red:1,green:86/255.0,blue:62/255.0)],startPoint:.leading,endPoint:.trailing)
                    .frame(height:9).clipShape(Capsule())
                Text(DeviationMap.mm(scale))
            }.font(.caption.monospacedDigit())
            if let cell=picked {
                HStack {
                    Text(DeviationMap.mm(cell.d)).font(.title3.bold().monospacedDigit())
                    Spacer()
                    Text("\(cell.count) Messpunkte").font(.caption).foregroundStyle(.secondary)
                }
                let s=String(format:"X %.3f    Y %.3f    Z %.3f m",cell.p.x,-cell.p.z,cell.p.y)
                Text(s.replacingOccurrences(of:".",with:",")).font(.footnote.monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.7)
            } else {
                Text(missed ? "Hier liegt kein Messpunkt vor." : "Feld antippen, um den Messpunkt zu prüfen")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(12).background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:18))
    }

    private func stat(_ label:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.76)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private func details(_ map:DeviationMap) -> some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                stat(map.trendTitle,map.trend)
                stat("Minimum",DeviationMap.mm(map.low))
                stat("Maximum",DeviationMap.mm(map.high))
            }
            Text(map.trendDirection).foregroundStyle(Color.accentColor).font(.caption.weight(.medium).monospacedDigit())
            HStack {
                stat("5. Perzentil",DeviationMap.mm(map.p05))
                stat("Median",DeviationMap.mm(map.median))
                stat("95. Perzentil",DeviationMap.mm(map.p95))
            }
            Divider()
            Text("\(map.cells.count) von \(map.width*map.height) Feldern belegt · \(DeviationMap.number("%.1f cm",map.grid*100)) Raster")
            Text(map.referenceText+". "+map.directionText)
            Text("Dunkelgrau bedeutet keine Messung. Je Feld zählt der mittlere Messpunkt. Die Randfarben gelten auch für größere Abweichungen.")
                .foregroundStyle(.secondary)
        }.font(.footnote)
    }

    private var settings:some View {
        DisclosureGroup("Raster, Messbereich und Farbskala",isExpanded:$advanced) {
            VStack(alignment:.leading,spacing:5) {
                Picker("Raster",selection:$options.grid) {
                    ForEach([0.02,0.05,0.10,0.20],id:\.self) { value in
                        Text("\(Int((value*100).rounded())) cm").tag(value)
                    }
                }
                Picker("Messbereich",selection:$options.band) {
                    ForEach([0.04,0.08,0.12,0.2,0.4],id:\.self) { value in
                        Text("±\(Int((value*100).rounded())) cm").tag(value)
                    }
                }
                Picker("Farbskala",selection:$scale) {
                    ForEach([0.01,0.02,0.05,0.10,0.20],id:\.self) { value in
                        Text("±\(Int((value*1000).rounded())) mm").tag(value)
                    }
                }
                Text("Der Messbereich begrenzt den Abstand zur Bezugsebene. Die Farbskala beeinflusst nur die Darstellung und den E57-Farbexport. Bei großen Flächen wird das Raster automatisch vergrößert.")
                    .font(.caption).foregroundStyle(.secondary)
            }.font(.subheadline).padding(.top,5)
        }.font(.subheadline.bold())
    }

    @MainActor private func calculate() async {
        let config=options, data=points
        result=nil; picked=nil; missed=false; fault=""; raster=nil
        if needsMarks {return}
        let work=Task.detached(priority:.userInitiated) {try DeviationMap.build(data,options:config)}
        do {
            let map=try await withTaskCancellationHandler(operation:{try await work.value},onCancel:{work.cancel()})
            try Task.checkCancellation()
            guard config==options else {return}
            raster=try map.image(scale)
            result=map
            #if targetEnvironment(simulator) && DEBUG
            if Fixture.mode=="inspection" {try Fixture.testDeviation(map,project:project)}
            #endif
        } catch {
            if !Task.isCancelled {
                fault=error.localizedDescription
                #if targetEnvironment(simulator) && DEBUG
                if Fixture.mode=="inspection" {Fixture.report(fault,error:true)}
                #endif
            }
        }
    }

    private func export(_ format:DeviationMap.FileFormat) {
        guard !exporting,let map=result,map.options==options else {return}
        exporting=true
        let current=project,range=scale
        Task { @MainActor in
            defer {exporting=false}
            do {
                let file=try await Task.detached(priority:.userInitiated) {
                    let dir=try exportURL(format.rawValue).deletingLastPathComponent()
                    let path=dir.appendingPathComponent("RaumScan-Flaeche."+format.rawValue)
                    try map.write(format,project:current,scale:range,to:path)
                    return path
                }.value
                exported=SharedFile(url:file)
            } catch {exportError=error.localizedDescription}
        }
    }

    private var shareMenu:some View {
        Menu {
            Button("PDF mit Farbkarte",systemImage:"doc.richtext") {export(.pdf)}
            Button("CSV mit Messwerten",systemImage:"tablecells") {export(.csv)}
            Button("E57 mit Farbwerten",systemImage:"cube.transparent") {export(.e57)}
        } label: {Label("Teilen",systemImage:"square.and.arrow.up")}
        .disabled(result?.options != options || exporting)
    }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    sourceBar
                    if !fault.isEmpty {
                        Label(fault,systemImage:"exclamationmark.triangle").font(.subheadline).foregroundStyle(.orange)
                    } else if let map=result,map.options==options,let raster {
                        graph(map,raster)
                        details(map)
                        Button {preview=true} label:{
                            Label("Abweichungen in 3D",systemImage:"cube").frame(maxWidth:.infinity)
                        }.buttonStyle(.bordered)
                    } else if !needsMarks {
                        ProgressView("Fläche auswerten …").frame(maxWidth:.infinity,minHeight:140)
                    }
                    settings
                    Text("Gefälle und Neigung stammen aus einer angepassten Ebene. Bei schiefen Flächen „Ausgleich“ wählen, um lokale Unebenheiten zu sehen. Für Wände drei Punkte setzen und „Lotrecht“ wählen.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("Automatisch gewählte Flächen und Möbel im Messbereich prüfen. Die Anzeige in mm ist keine Genauigkeitsgarantie. Kein Nachweis für eine Bauabnahme.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding()
            }
            .navigationTitle("Fläche prüfen").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) { Button("Fertig"){ dismiss() }.disabled(exporting) }
                ToolbarItem(placement:.topBarTrailing) { if exporting {ProgressView()} else {shareMenu} }
            }
            .disabled(exporting)
            .task(id:options) { await calculate() }
            .onChange(of:scale) { _,new in
                do { raster=try result?.image(new) } catch {fault=error.localizedDescription}
            }
        }
        .sheet(item:$exported){ Share(url:$0.url) }
        .fullScreenCover(isPresented:$preview) {
            if let result {DeviationSpace(points:result.points(scale:scale),grid:Float(result.grid))}
        }
        .alert("Export fehlgeschlagen",isPresented:Binding(get:{!exportError.isEmpty},set:{if !$0 {exportError=""}})){
            Button("OK"){}
        } message:{Text(exportError)}
    }
}

private struct DeviationSpace:View {
    let points:[Point]
    let grid:Float
    @Environment(\.dismiss) private var dismiss
    @State private var measure=""
    @State private var angle=ViewAngle.free
    var body:some View {
        NavigationStack {
            VStack {
                Viewer(points:points,bounds:bounds,model:nil,measurement:$measure,voxel:grid,angle:angle,pointScale:1.6,fitView:true)
                    .id(angle)
                if !measure.isEmpty {Text(measure).font(.footnote.monospacedDigit()).foregroundStyle(Color.accentColor)}
                Picker("Blick",selection:$angle) {
                    ForEach(ViewAngle.allCases,id:\.self){ a in Text(a.rawValue).tag(a) }
                }.pickerStyle(.segmented).padding()
            }.navigationTitle("Messpunkte").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Fertig"){ dismiss() } }
        }
    }
    private var bounds:Bounds {points.reduce(into:Bounds()){$0.add($1.p)}}
}
