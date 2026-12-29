import SwiftUI
import CoreML
import Vision
import ImageIO

enum PhotoTools {
    /// Decode from disk at the displayed size. Never materialize the full
    /// collection of high-resolution pictures just to show a grid.
    static func thumbnail(_ url: URL, max: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceShouldCacheImmediately:true,
                kCGImageSourceThumbnailMaxPixelSize:max
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage:image)
    }
}

struct PhotoView: View {
    let url: URL
    var fullSize = false
    @State private var bitmap: UIImage?
    @State private var broken = false
    var body: some View {
        Group {
            if let bitmap { Image(uiImage:bitmap).resizable() }
            else if broken { Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange) }
            else { ProgressView() }
        }
        .task(id:url) {
            bitmap = nil
            broken = false
            let path = url, pixels = fullSize ? 2048 : 360
            let result = await Task.detached(priority:.utility) { PhotoTools.thumbnail(path,max:pixels) }.value
            guard !Task.isCancelled else { return }
            bitmap = result
            broken = result == nil
        }
    }
}

struct ImageAnalysis {
    var labels = [String]()
    var text = [String]()
    var codes = [String]()

    static let words = [
        "furniture":"Möbel","chair":"Stuhl","seat":"Sitz","table":"Tisch","desk":"Schreibtisch",
        "cup":"Tasse","mug":"Becher","bottle":"Flasche","vase":"Vase","bowl":"Schüssel",
        "shoe":"Schuh","sneaker":"Turnschuh","plant":"Pflanze","tree":"Baum","dog":"Hund","cat":"Katze",
        "person":"Person","people":"Menschen","building":"Gebäude","indoor":"Innenraum","room":"Raum",
        "architecture":"Architektur","wall":"Wand","house":"Haus","street":"Straße","car":"Auto",
        "vehicle":"Fahrzeug","bicycle":"Fahrrad","computer":"Computer","electronics":"Elektronik",
        "window":"Fenster","door":"Tür","lamp":"Lampe","bed":"Bett","floor":"Boden","shelf":"Regal",
        "outdoor":"Draußen","night_sky":"Nachthimmel","sky":"Himmel","ceiling":"Decke","roof":"Dach",
        "sign":"Schild","text":"Schrift","doorway":"Türöffnung","tool":"Werkzeug","shelf_unit":"Regal",
        "wood":"Holz","glass":"Glas","wheel":"Rad","kitchen":"Küche","staircase":"Treppe"
    ]
    static func name(_ identifier: String) -> String {
        words[identifier] ?? identifier.replacingOccurrences(of:"_",with:" ")
    }
    static func run(_ url: URL) throws -> Self {
        guard let image = PhotoTools.thumbnail(url,max:2048)?.cgImage else { throw RecordIssue.corrupt }
        let findings = try OnDeviceSearch.examine(image,reading:true,objects:false).findings
        return Self(labels:findings.filter{$0.kind.mayTag}.map(\.content),
                    text:findings.filter{$0.kind == .text}.map(\.content),
                    codes:findings.filter{$0.kind == .code}.map(\.content))
    }
}

struct ImageInspector: View {
    @Binding var project: Project
    let files: [FrameItem]
    @Binding var settings: RebuildSettings
    let remember: ([String]) -> Void
    @State var index: Int
    @State private var look:FrameAppearance = .automatic
    @State private var header: FrameHeader?
    @State private var result: ImageAnalysis?
    @State private var message = ""
    @State private var working = false
    @State private var analysis: Task<Void,Never>?
    private var item: FrameItem { files[index] }

    private func examine() {
        let path = item.photo
        working = true
        message = ""
        analysis = Task { @MainActor in
            defer { working = false }
            do {
                let info = try await Task.detached(priority:.userInitiated) { try ImageAnalysis.run(path) }.value
                guard !Task.isCancelled, path == item.photo else { return }
                result = info
                if info.text.isEmpty && info.labels.isEmpty && info.codes.isEmpty { message = "Keine eindeutigen Treffer." }
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
    var body: some View {
        ScrollView {
            VStack(spacing:16) {
                FramePicker(look:$look)
                FramePreview(frame:item,look:look,pixels:2048)
                    .aspectRatio(header.map { CGFloat($0.imageWidth)/CGFloat($0.imageHeight) } ?? 0.75,contentMode:.fit)
                    .frame(maxWidth:.infinity,maxHeight:436)
                    .clipShape(RoundedRectangle(cornerRadius:18))
                HStack {
                    Button("Zurück",systemImage:"chevron.left") { index -= 1 }.disabled(index==0 || working)
                    Spacer()
                    Text("\(index+1) / \(files.count)").font(.subheadline.monospacedDigit())
                    Spacer()
                    Button("Weiter",systemImage:"chevron.right") { index += 1 }.disabled(index==files.count-1 || working)
                }.buttonStyle(.bordered)
                if let header {
                    let depthView=look.showsDepth(header)
                    HStack {
                        Text(String(format:"%.2f s",header.seconds))
                        Spacer()
                        Text(depthView ? "LiDAR":header.hasImage ? "JPEG":"PNG")
                        Spacer()
                        Text("\(depthView ? header.height:header.imageWidth) × \(depthView ? header.width:header.imageHeight)")
                        Spacer()
                        Text(header.viaAR ? "ARKit" : "LiDAR")
                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if depthView {
                        Text("Helle Flächen liegen näher an der Kamera. Schwarz bedeutet, dass hier keine gültige Tiefe vorliegt. „Original teilen“ gibt das gespeicherte Bild weiter.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if header.manual == true || header.depthFraction != nil {
                        HStack {
                            if header.manual == true { Label("Manuell",systemImage:"camera.fill") }
                            Spacer()
                            if let ratio = header.depthFraction { Text("Gültige Tiefe \(Int((ratio*100).rounded())) %") }
                        }.font(.caption.monospacedDigit()).foregroundStyle(.mint)
                    }
                }
                NavigationLink {
                    PhotoMeasure(project:$project,files:files,start:index,appearance:look)
                } label: {
                    Label("Im Bild messen",systemImage:"ruler").frame(maxWidth:.infinity)
                }.buttonStyle(.bordered).controlSize(.large)
                Toggle("Für Berechnung und ZIP nutzen",isOn:Binding(
                    get:{ !settings.skip.contains(item.id) },
                    set:{ if $0 { settings.skip.remove(item.id) } else { settings.skip.insert(item.id) } }
                )).font(.subheadline)
                if header?.hasImage == true {
                    Button(action:examine) {
                        if working { ProgressView().frame(maxWidth:.infinity) }
                        else { Label("Bild lokal erkennen",systemImage:"viewfinder").frame(maxWidth:.infinity) }
                    }.buttonStyle(.borderedProminent).controlSize(.large).disabled(working)
                    Text("Apple Vision sucht nach Bildinhalten, Beschriftungen und Codes. Die Erkennung erfolgt auf diesem Gerät.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let result {
                    if !result.labels.isEmpty {
                        Text(result.labels.joined(separator:" · ")).font(.headline)
                        Button("Als Suchbegriffe übernehmen",systemImage:"tag") {
                            remember(result.labels)
                            message = "Suchbegriffe am Projekt gespeichert."
                        }.buttonStyle(.bordered)
                    }
                    ForEach(result.codes.indices,id:\.self) { i in
                        Label(result.codes[i],systemImage:"barcode").textSelection(.enabled)
                    }
                    if !result.text.isEmpty {
                        Text(result.text.joined(separator:"\n"))
                            .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                            .padding().background(.quaternary,in:RoundedRectangle(cornerRadius:16))
                    }
                }
                if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }.padding()
        }.navigationTitle("Bild "+item.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ShareLink(item:item.photo) { Text("Original teilen").font(.subheadline) }
        }
        .task(id:item.id) {
            message = ""
            result = nil
            do { header = try item.header() } catch { header = nil; message = error.localizedDescription }
        }
        .onDisappear { analysis?.cancel() }
    }
}
