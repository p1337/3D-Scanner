import SwiftUI

/// A mark is stored in the project's fixed metric coordinates. Changing the
/// photo changes only its projection, never the underlying measurement.
struct PhotoMeasure: View {
    @Binding var project: Project
    let files: [FrameItem]
    @EnvironmentObject private var storage: Storage
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    @State private var look:FrameAppearance
    @State private var depth: PhotoDepth?
    @State private var image: (id:Int,bitmap:UIImage)?
    @State private var chain: Survey
    @State private var labels = [Int:SIMD2<Float>]()
    @State private var hint = ""
    @State private var edit = false
    @State private var discard = false
    @State private var dirty = false
    @State private var name = ""
    @State private var message: String?
    @State private var zoom: CGFloat = 1
    @State private var center = CGPoint(x:0.5,y:0.5)
    private var frame: FrameItem { files[index] }
    private var useMask: Bool { project.useFrameMasks ?? true }

    init(project: Binding<Project>,files: [FrameItem],start: Int,initial: Survey = Survey(),appearance:FrameAppearance = .automatic) {
        _look=State(initialValue:appearance)
        self._project = project
        self.files = files
        _index = State(initialValue:start)
        _chain = State(initialValue:initial)
        _dirty = State(initialValue:!initial.marks.isEmpty)
    }
    private func refresh(_ depth: PhotoDepth) {
        labels = [:]
        for (i,p) in chain.marks.enumerated() {
            if let uv = depth.projection(p,masked:useMask) { labels[i] = uv }
        }
    }

    private func pick(_ location: CGPoint,size: CGSize) {
        guard let depth,size.width>1,size.height>1,!chain.closed else { return }
        let x = center.x+(location.x/size.width-0.5)/zoom
        let y = center.y+(location.y/size.height-0.5)/zoom
        guard let hit = depth.hit(SIMD2(Float(x),Float(y)),masked:useMask,highConfidence:project.highConfidenceOnly==true) else {
            hint = "Kein sicherer Tiefenwert. Auf eine Fläche tippen."
            return
        }
        guard project.crop.contains(hit.point) else { hint = "Punkt außerhalb des 3D-Ausschnitts.";return }
        guard chain.add(hit.point) else { hint = "Punkt schon gesetzt oder 100 Punkte erreicht.";return }
        UISelectionFeedbackGenerator().selectionChanged()
        dirty = true
        hint = ""
        labels[chain.marks.count-1] = hit.image

    }

    private func changeZoom(_ value: CGFloat) {
        zoom = value
        let pad = 0.5/value
        if let uv = labels[chain.marks.count-1],value>1 {
            center = CGPoint(x:max(pad,min(1-pad,CGFloat(uv.x))),y:max(pad,min(1-pad,CGFloat(uv.y))))
        } else { center = CGPoint(x:0.5,y:0.5) }
    }
    private func save() {
        let title = String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(70))
        let item = MeasureRecord(name:title,marks:chain.marks,closed:chain.closed)
        guard item.valid else { message = "Kurz benennen und erneut sichern.";return }
        var copy = project
        let list = copy.measurements ?? []
        guard list.count<48 else { message = "In diesem Projekt sind bereits 48 Messungen gespeichert.";return }
        copy.measurements = list+[item]
        do {
            try copy.save()
            project = copy
            if storage.automatic { storage.backup(copy) }
            dirty = false
            hint = "Unter „3D messen“ gespeichert."
        } catch { message = error.localizedDescription }
    }

    private func format(_ meters: Double) -> String {
        meters.formatted(.number.locale(Locale(identifier:"de_DE")).precision(.fractionLength(3)))+" m"
    }

    private func draw(_ gc:inout GraphicsContext,_ size:CGSize) {
        func point(_ i:Int) -> CGPoint? {
            guard let uv=labels[i] else {return nil}
            return CGPoint(x:((CGFloat(uv.x)-center.x)*zoom+0.5)*size.width,
                           y:((CGFloat(uv.y)-center.y)*zoom+0.5)*size.height)
        }
        for (i,segment) in chain.edges.enumerated() {
            guard let a=point(i),let b=point((i+1)%chain.marks.count) else {continue}
            var path=Path()
            path.move(to:a)
            path.addLine(to:b)
            gc.stroke(path,with:.color(.black.opacity(0.7)),lineWidth:4)
            gc.stroke(path,with:.color(Color.accentColor),lineWidth:2)
            if hypot(b.x-a.x,b.y-a.y)>96 && chain.marks.count<=8 {
                let x=(a.x+b.x)*0.5, y=(a.y+b.y)*0.5
                let badge=CGRect(x:x-37,y:y-11,width:74,height:22)
                gc.fill(Path(roundedRect:badge,cornerRadius:11),with:.color(.black.opacity(0.8)))
                gc.draw(Text(format(segment.length)).font(.caption2.bold()).foregroundColor(.white),at:CGPoint(x:x,y:y))
            }
        }
        for i in chain.marks.indices {
            guard let p=point(i) else {continue}
            let rect = CGRect(x:p.x-4.5,y:p.y-4.5,width:9,height:9)
            gc.fill(Path(ellipseIn:rect),with:.color(Color.accentColor))
            gc.stroke(Path(ellipseIn:rect),with:.color(.black),lineWidth:1.5)
            let label = CGRect(x:p.x-10,y:p.y-28,width:20,height:20)
            gc.fill(Path(ellipseIn:label),with:.color(.black.opacity(0.72)))
            gc.draw(Text(String(i+1)).font(.system(size:10,weight:.bold)).foregroundColor(.white),
                    at:CGPoint(x:label.midX,y:label.midY))
        }
    }

    private func panel(_ input: PhotoDepth,bitmap: UIImage) -> some View {
        let aspect = CGFloat(input.header.imageWidth)/CGFloat(input.header.imageHeight)
        return Color.clear.aspectRatio(aspect,contentMode:.fit)
            .overlay {
                GeometryReader { view in
                    let size = view.size
                    Image(uiImage:bitmap).resizable()
                        .frame(width:size.width*zoom,height:size.height*zoom)
                        .position(x:size.width*(0.5+(0.5-center.x)*zoom),y:size.height*(0.5+(0.5-center.y)*zoom))
                    Canvas { gc,canvas in draw(&gc,canvas) }
                        .contentShape(Rectangle())
                        .onTapGesture { location in pick(location,size:size) }
                }
            }.clipShape(RoundedRectangle(cornerRadius:16))
    }

    private var selector: some View {
        HStack {
            Button { index -= 1 } label: { Image(systemName:"chevron.left").frame(width:28,height:30) }
                .disabled(index==0).accessibilityLabel("Voriges Bild")
            Text("\(index+1) / \(files.count)").font(.subheadline.monospacedDigit())
            Button { index += 1 } label: { Image(systemName:"chevron.right").frame(width:28,height:30) }
                .disabled(index+1>=files.count).accessibilityLabel("Nächstes Bild")
            Spacer()
            Button { changeZoom(zoom==1 ? 2:1) } label: {
                Label(zoom==1 ? "2×":"1×",systemImage:zoom==1 ? "plus.magnifyingglass":"minus.magnifyingglass")
            }
        }.buttonStyle(.bordered)
    }

    private var details: some View {
        VStack(alignment:.leading,spacing:6) {
            if !hint.isEmpty { Text(hint).font(.footnote.bold()).foregroundStyle(Color.accentColor) }
            if let p = chain.marks.last {
                let m = Survey.zUp(p)
                Text("X \(format(m.x))   Y \(format(m.y))   Z \(format(m.z))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            }
            if chain.closed, let f = chain.face {
                Text(String(format:"Fläche %.3f m² · Umfang %.3f m",locale:Locale(identifier:"de_DE"),f.area,chain.total))
                    .font(.subheadline.bold())
            } else if let last = chain.edges.last {
                Text("Strecke \(format(last.length)) · Gesamt \(format(chain.total))").font(.subheadline.bold())
            }
            Text("Im Foto auf Messpunkte tippen. Mit den Pfeilen das Bild wechseln. Verdeckte Marken bleiben gespeichert. 2× vergrößert den Bereich um den letzten Punkt.")
                .font(.footnote).foregroundStyle(.secondary)
            if project.cleanedGeometry==true {
                Text("Die Tiefenbilder zeigen auch nachträglich entfernte Teile.").font(.footnote).foregroundStyle(.orange)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private var actions: some View {
        HStack {
            Button { chain.undo(); if let depth { refresh(depth) }; hint=""; dirty = !chain.marks.isEmpty }
              label: { Image(systemName:"arrow.uturn.backward") }
                .disabled(chain.marks.isEmpty).accessibilityLabel("Rückgängig")
            if !chain.closed,chain.marks.count>=3 {
                Button("Schließen") {
                    if chain.close(tolerance:min(0.06,max(0.01,2*Double(project.voxelSize ?? 0.01)))) {
                        dirty = true
                        hint = ""
                    } else { hint = "Keine ebene, überkreuzungsfreie Fläche." }
                }
            }
            Spacer()
            Button("Sichern") {
                name = "Bild "+frame.name+" · Messung "+String((project.measurements ?? []).count+1)
                edit = true
            }.primaryControl().disabled(!dirty || storage.working)
        }.buttonStyle(.bordered).padding(.horizontal).padding(.vertical,8).background(.bar)
    }

    var body: some View {
        ScrollView {
            VStack(spacing:12) {
                selector
                FramePicker(look:$look)
                if let depth,let image,image.id==frame.id { panel(depth,bitmap:image.bitmap).frame(maxHeight:480) }
                else if hint.isEmpty { ProgressView("Tiefendaten laden …").frame(height:230) }
                details
            }.padding(.horizontal).padding(.bottom)
        }
        .navigationTitle("Im Bild messen").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge:.bottom) { actions }
        .navigationBarBackButtonHidden(dirty)
        .toolbar {
            if dirty {
                ToolbarItem(placement:.topBarLeading) {
                    Button("Zurück",systemImage:"chevron.left") { discard = true }
                }
            }
        }
        .confirmationDialog("Messung verwerfen?",isPresented:$discard) {
            Button("Verwerfen und schließen",role:.destructive) { dismiss() }
        }
        .alert("Messung benennen",isPresented:$edit) {
            TextField("Name",text:$name)
            Button("Abbrechen",role:.cancel) {}
            Button("Sichern") { save() }
        }
        .alert("Messung",isPresented:Binding(get:{message != nil},set:{if !$0 {message=nil}})) {
            Button("OK") {message=nil}
        } message:{Text(message ?? "")}
        .task(id:frame.name+look.rawValue) {
            depth = nil
            image = nil
            labels = [:]
            hint = ""
            changeZoom(1)
            let file = frame, scale = project.scaleFromSensor ?? 1, method=look
            do {
                let (result,bitmap) = try await Task.detached { () throws -> (PhotoDepth,UIImage) in
                    let pair = try PhotoDepth(file,projectScale:scale)
                    guard let photo = PhotoTools.calibrated(file,look:method,max:2048),
                          abs(photo.size.width/photo.size.height-CGFloat(pair.header.imageWidth)/CGFloat(pair.header.imageHeight))<0.01 else {
                        throw RecordIssue.corrupt
                    }
                    return (pair,photo)
                }.value
                guard !Task.isCancelled, frame.id==file.id else {return}
                image = (file.id,bitmap)
                depth = result
                refresh(result)
            } catch { if !Task.isCancelled {hint = error.localizedDescription} }
        }
        .interactiveDismissDisabled(dirty)
    }
}
