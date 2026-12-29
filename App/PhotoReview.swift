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

    private static let words = [
        "furniture":"Möbel","chair":"Stuhl","seat":"Sitz","table":"Tisch","desk":"Schreibtisch",
        "cup":"Tasse","mug":"Becher","bottle":"Flasche","vase":"Vase","bowl":"Schüssel",
        "shoe":"Schuh","sneaker":"Turnschuh","plant":"Pflanze","tree":"Baum","dog":"Hund","cat":"Katze",
        "person":"Person","people":"Menschen","building":"Gebäude","indoor":"Innenraum","room":"Raum",
        "architecture":"Architektur","wall":"Wand","house":"Haus","street":"Straße","car":"Auto",
        "vehicle":"Fahrzeug","bicycle":"Fahrrad","computer":"Computer","electronics":"Elektronik",
        "window":"Fenster","door":"Tür","lamp":"Lampe","bed":"Bett","floor":"Boden","shelf":"Regal",
        "wood":"Holz","glass":"Glas","wheel":"Rad","kitchen":"Küche","staircase":"Treppe"
    ]
    /// Requests run via Vision locally. The supported compute devices can vary
    /// by request revision, OS and hardware. Respect a CPU/GPU-only fallback.
    static func run(_ url: URL) throws -> Self {
        guard let image = PhotoTools.thumbnail(url,max:2048)?.cgImage else { throw RecordIssue.corrupt }
        let classes = VNClassifyImageRequest()
        let lines = VNRecognizeTextRequest()
        let codes = VNDetectBarcodesRequest()
        lines.recognitionLevel = .accurate
        lines.recognitionLanguages = ["de-DE","en-US"]
        lines.usesLanguageCorrection = true
        let requests: [VNRequest] = [classes,lines,codes]
        for request in requests {
            if let stages = try? request.supportedComputeStageDevices {
                for device in stages[.main] ?? [] {
                    if case .neuralEngine = device {
                        request.setComputeDevice(device,for:.main)
                        break
                    }
                }
            }
        }
        let handler = VNImageRequestHandler(cgImage:image,orientation:.up,options:[:])
        try handler.perform(requests)
        var result = Self()
        for item in (classes.results ?? []).filter({ $0.confidence >= 0.33 }).prefix(8) {
            let name = Self.words[item.identifier] ?? item.identifier.replacingOccurrences(of:"_",with:" ")
            if !result.labels.contains(name) { result.labels.append(name) }
        }
        result.text = (lines.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        result.codes = (codes.results ?? []).compactMap { $0.payloadStringValue }
        return result
    }
}

struct ImageInspector: View {
    @Binding var project: Project
    let files: [FrameItem]
    @Binding var settings: RebuildSettings
    let remember: ([String]) -> Void
    @State var index: Int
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
                PhotoView(url:item.photo,fullSize:true)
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
                    HStack {
                        Text(String(format:"%.2f s",header.seconds))
                        Spacer()
                        Text(header.hasImage ? "JPEG" : "Tiefenbild")
                        Spacer()
                        Text("\(header.imageWidth) × \(header.imageHeight)")
                        Spacer()
                        Text(header.viaAR ? "ARKit" : "LiDAR")
                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if header.manual == true || header.depthFraction != nil {
                        HStack {
                            if header.manual == true { Label("Manuell",systemImage:"camera.fill") }
                            Spacer()
                            if let ratio = header.depthFraction { Text("Gültige Tiefe \(Int((ratio*100).rounded())) %") }
                        }.font(.caption.monospacedDigit()).foregroundStyle(.mint)
                    }
                }
                NavigationLink {
                    PhotoMeasure(project:$project,files:files,start:index)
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
            ShareLink(item:item.photo) { Image(systemName:"square.and.arrow.up") }.accessibilityLabel("Bild teilen")
        }
        .task(id:item.id) {
            message = ""
            result = nil
            do { header = try item.header() } catch { header = nil; message = error.localizedDescription }
        }
        .onDisappear { analysis?.cancel() }
    }
}
