import SwiftUI

struct PrivacyStudio: View {
    let files: [FrameItem]
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var photos = [Int:PrivacyPhoto]()
    @State private var hand: CGRect?
    @State private var faces = true
    @State private var writing = true
    @State private var refresh = UUID()
    @State private var error = ""
    @State private var busy = false
    @State private var job: Task<Void,Never>?
    @State private var share: SharedFile?
    @State private var progress = 0.0
    @State private var displayed: (id:Int, bitmap:UIImage)?
    @State private var pending = [Int:[CGRect]]()
    private enum Tool: String,CaseIterable { case mark = "Markieren", erase = "Entfernen", pan = "Scrollen" }
    @State private var tool = Tool.mark
    @State private var cancel = false
    private var frame: FrameItem { files[index] }
    private var active: PrivacyPhoto? {files.isEmpty ? nil : photos[frame.id]}
    private var checked: [PrivacyPhoto] {photos.values.filter(\.reviewed).sorted{$0.id<$1.id}}

    private func load() async {
        hand = nil
        error = ""
        displayed = nil
        guard !files.isEmpty else {return}
        let input = frame,hasFaces = faces,hasWriting = writing,existing = active
        let child = Task.detached(priority:.userInitiated) { () throws -> (PrivacyPhoto,UIImage) in
            guard let bitmap = PhotoTools.thumbnail(input.photo,max:2048),let image = bitmap.cgImage else {
                throw RecordIssue.corrupt
            }
            try Task.checkCancellation()
            if let existing { return (existing,bitmap) }
            return (try PrivacyPhoto.analyze(input,image:image,faces:hasFaces,writing:hasWriting),bitmap)
        }
        do {
            let (loaded,bitmap) = try await withTaskCancellationHandler(operation:{try await child.value},onCancel:{child.cancel()})
            if !Task.isCancelled,frame.id==input.id {
                var item = loaded
                #if targetEnvironment(simulator) && DEBUG
                if Fixture.mode=="privacy" {
                    try Fixture.review(&item)
                }
                #endif
                if let manual = pending.removeValue(forKey:item.id) { item.manual = manual }
                photos[item.id]=item
                displayed = (item.id,bitmap)
            }
        } catch {
            if !Task.isCancelled {
                self.error = error.localizedDescription
                #if targetEnvironment(simulator) && DEBUG
                if Fixture.mode=="privacy" { Fixture.report(self.error,error:true) }
                #endif
            }
        }
    }

    private func detectAgain() {
        if let old=active { pending[frame.id]=old.manual }
        photos.removeValue(forKey:frame.id)
        refresh = UUID()
    }

    private func export(single: PrivacyPhoto?) {
        guard !busy else {return}
        let picked = checked
        guard single != nil || !picked.isEmpty else {return}
        error = ""
        progress = 0
        busy = true
        job = Task { @MainActor in
            defer {busy=false;job=nil}
            let task = Task.detached(priority:.userInitiated) {
                if var picture = single {
                    picture.reviewed=true
                    let url = try exportURL("jpg").deletingLastPathComponent().appendingPathComponent("Kopie-"+picture.source.name+".jpg")
                    try Task.checkCancellation()
                    try picture.jpeg().write(to:url,options:.atomic)
                    return url
                }
                let url = try exportURL("zip").deletingLastPathComponent().appendingPathComponent("Gepruefte-Fotos.zip")
                try PrivacyPhoto.write(picked,to:url) { value in
                    Task { @MainActor in if busy {progress=value} }
                }
                return url
            }
            do {
                let url = try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
                try Task.checkCancellation()
                share = SharedFile(url:url)
            } catch is CancellationError {self.error="Export abgebrochen."}
            catch {self.error=error.localizedDescription}
        }
    }

    private func change(_ update:(inout PrivacyPhoto)->Void) {
        guard var photo=active else {return}
        photo.reviewed = false
        update(&photo)
        photos[photo.id]=photo
    }
    private func panel(_ photo: PrivacyPhoto,bitmap: UIImage) -> some View {
        Color.clear.aspectRatio(photo.aspect,contentMode:.fit)
            .overlay {
                GeometryReader { geo in
                    let size = geo.size
                    Image(uiImage:bitmap).resizable().frame(width:size.width,height:size.height)
                    Canvas { gc,canvas in
                        let transform=CGAffineTransform(scaleX:canvas.width,y:canvas.height)
                        for region in photo.regions {
                            gc.fill(Path(region.applying(transform)),with:.color(.black))
                        }
                        if let hand {
                            let path=Path(hand.applying(transform))
                            gc.fill(path,with:.color(.black.opacity(0.7)))
                            gc.stroke(path,with:.color(.mint),lineWidth:1.5)
                        }
                    }.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance:3).onChanged { d in
                            hand = PrivacyPhoto.area(from:d.startLocation,to:d.location,size:size)
                        }.onEnded { d in
                            if let rect=PrivacyPhoto.area(from:d.startLocation,to:d.location,size:size) {
                                change {$0.manual.append(rect)}
                            }
                            hand=nil
                        },including:tool == .mark ? .all:.none)
                        .simultaneousGesture(SpatialTapGesture().onEnded { v in
                            let point = CGPoint(x:v.location.x/size.width,y:v.location.y/size.height)
                            guard var edited = active else { return }
                            edited.removeCover(at:point)
                            photos[edited.id]=edited
                        },including:tool == .erase ? .all:.none)
                }
            }.clipShape(RoundedRectangle(cornerRadius:14))
    }

    private var navigation: some View {
        HStack {
            Button {index-=1} label:{ Image(systemName:"chevron.left").frame(width:24,height:28) }
                .disabled(index==0).accessibilityLabel("Voriges Bild")
            Text("\(index+1) / \(files.count)").font(.subheadline.monospacedDigit())
            Button {index+=1} label:{Image(systemName:"chevron.right").frame(width:24,height:28)}
                .disabled(index+1>=files.count).accessibilityLabel("Nächstes Bild")
            Spacer()
            Menu {
                Toggle("Gesichter",isOn:$faces)
                Toggle("Text und Codes",isOn:$writing)
                Divider()
                Button("Für dieses Bild neu suchen",systemImage:"arrow.triangle.2.circlepath") { detectAgain() }
                Button("Automatische Flächen entfernen",role:.destructive) {
                    change {$0.automatic.removeAll()}
                }
                Text("Neue Einstellungen gelten für neue Bilder. Eine neue Suche behält eigene Flächen.")
            } label:{Label("Suche",systemImage:"slider.horizontal.3")}
        }.buttonStyle(.bordered)
    }

    private func controls(_ item: PrivacyPhoto) -> some View {
        VStack(spacing:8) {
            HStack {
                Picker("Werkzeug",selection:$tool) {
                    ForEach(Tool.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                Button {change{_ = $0.manual.popLast()}} label:{ Image(systemName:"arrow.uturn.backward") }
                    .buttonStyle(.bordered).disabled(item.manual.isEmpty).accessibilityLabel("Letzte eigene Fläche entfernen")
            }
            if !item.incomplete.isEmpty {
                Text("Erkennung fehlgeschlagen · "+item.incomplete.joined(separator:", ")+". Bitte von Hand abdecken.")
                    .foregroundStyle(.orange).font(.footnote)
            }
            Text((tool == .erase ? "Zum Entfernen eine schwarze Fläche antippen. " : "Zum Schwärzen ein Rechteck ziehen. ")+"Prüfe jedes Bild, die Erkennung kann Personen, Spiegelungen oder Text übersehen.")
                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
            HStack {
                Button { export(single:item) } label:{ Label("Kopie teilen",systemImage:"square.and.arrow.up") }
                    .buttonStyle(.bordered)
                Spacer()
                Button(item.reviewed ? "Aus ZIP nehmen":"Geprüft ins ZIP") {
                    let add = !item.reviewed
                    change {$0.reviewed=add}
                    if add && index+1<files.count {index+=1}
                }.buttonStyle(.borderedProminent)
            }.font(.subheadline).lineLimit(1).minimumScaleFactor(0.78)
            Text("Geteilt werden neu berechnete JPEGs mit bis zu 4096 Pixeln. Originale, Tiefendaten, Kamerapositionen und Standorte bleiben im Projekt.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:12) {
                    if !files.isEmpty { navigation } else {Text("Keine Fotos ausgewählt.")}
                    if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.orange) }
                    if let active,let displayed,displayed.id==active.id {
                        panel(active,bitmap:displayed.bitmap).frame(maxHeight:438).id(active.id)
                        controls(active)
                    } else if !files.isEmpty && error.isEmpty { ProgressView("Erkennung auf dem iPhone …").frame(height:300) }
                }.padding(.horizontal)
            }
            .navigationTitle("Fotos schwärzen").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Fertig") {
                if checked.isEmpty && photos.values.allSatisfy({$0.manual.isEmpty}) && pending.values.allSatisfy({$0.isEmpty}) { dismiss() }
                else { cancel=true }
            }}
            .safeAreaInset(edge:.bottom) {
                Button {export(single:nil)} label:{
                    Label("Geprüfte Fotos teilen · \(checked.count)",systemImage:"archivebox")
                        .frame(maxWidth:.infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(checked.isEmpty).padding()
            }
            .disabled(busy)
            .overlay {
                if busy {
                    VStack(spacing:14) {
                        ProgressView(value:progress).frame(width:215)
                        Button("Abbrechen",role:.cancel) {job?.cancel()}
                    }.padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
                }
            }
            .confirmationDialog("Auswahl und Schwärzungen verwerfen? Das Original bleibt unverändert.",isPresented:$cancel) {
                Button("Schließen",role:.destructive) { dismiss() }
            }
            .task(id:String(index)+refresh.uuidString) {await load()}
            .sheet(item:$share) { Share(url:$0.url) }
            .onDisappear { job?.cancel() }
        }
        .interactiveDismissDisabled(busy || !checked.isEmpty)
    }
}
