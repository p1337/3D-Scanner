import SwiftUI
import UniformTypeIdentifiers

extension Project {
    func e57(_ points: [Point]) throws -> URL {
        var xyz = [Float](), rgb = [UInt8]()
        for point in points where crop.contains(point.p) {
            xyz.append(contentsOf: [point.p.x,-point.p.z,point.p.y])
            rgb.append(contentsOf: [point.rgb.x,point.rgb.y,point.rgb.z])
        }
        guard !xyz.isEmpty else { throw ScanError.empty }
        let url = folder.appendingPathComponent("RaumScan.e57")
        let temporary = folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard writeE57(temporary.path, xyz, rgb, Int32(xyz.count/3), UUID().uuidString, UUID().uuidString) == 1
        else { throw CocoaError(.fileWriteUnknown) }
        try Data(contentsOf: temporary).write(to: url, options: .atomic)
        return url
    }
}

final class Storage: ObservableObject {
    @Published var status = ""
    @Published var working = false
    @Published var generation = 0
    @Published var destination = UserDefaults.standard.string(forKey: "folderName") ?? ""
    @Published var automatic = UserDefaults.standard.bool(forKey: "auto") {
        didSet { UserDefaults.standard.set(automatic, forKey: "auto") }
    }
    private let queue = DispatchQueue(label: "RaumScan.store")
    func choose(_ url: URL) throws {
        guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        defer { url.stopAccessingSecurityScopedResource() }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(bookmark, forKey: "folder")
        destination = url.lastPathComponent
        UserDefaults.standard.set(destination, forKey: "folderName")
        automatic = false
        status = "Zielordner gewählt"
    }
    func perform(_ work: @escaping () throws -> String) {
        working = true
        status = "Datei wird verarbeitet …"
        queue.async {
            let text: String
            do { text = try work() } catch { text = "Fehler · " + error.localizedDescription }
            DispatchQueue.main.async {
                self.status = text
                self.working = false
                self.generation += 1
            }
        }
    }
    func backup(_ project: Project, offload: Bool = false) {
        guard let bookmark = UserDefaults.standard.data(forKey: "folder") else {
            status = "Bitte zuerst einen Zielordner wählen."
            return
        }
        perform {
            var stale = false
            let root = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
            guard !stale, root.startAccessingSecurityScopedResource() else { throw CocoaError(.fileWriteNoPermission) }
            defer { root.stopAccessingSecurityScopedResource() }
            let target = root.appendingPathComponent("RaumScan-\(project.id).raumscan")
            var blob = try JSONEncoder().encode(project)
            blob.append(10)
            let raw = try Data(contentsOf: project.folder.appendingPathComponent("cloud.bin"))
            guard raw.count == project.count * 15 else { throw CocoaError(.fileReadCorruptFile) }
            blob.append(raw)
            var coordination: NSError?, failure: Error?
            NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordination) { url in
                do {
                    try blob.write(to: url, options: .atomic)
                    guard try Data(contentsOf: url) == blob else { throw CocoaError(.fileWriteUnknown) }
                } catch { failure = error }
            }
            if let error = coordination ?? (failure as NSError?) { throw error }
            if offload { try FileManager.default.removeItem(at: project.folder) }
            return project.name + (offload ? " · ausgelagert" : " · Sicherung geschrieben")
        }
    }
    func restore(_ url: URL) {
        perform {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            var coordination: NSError?, result: Result<Data,Error>?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordination) { actual in
                result = Result {
                    guard (try actual.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) < 12_000_000 else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    return try Data(contentsOf: actual)
                }
            }
            if let coordination { throw coordination }
            guard let data = try result?.get(), let split = data.firstIndex(of: 10) else { throw CocoaError(.fileReadCorruptFile) }
            var p = try JSONDecoder().decode(Project.self, from: data.prefix(split))
            let raw = data.dropFirst(split+1)
            guard (1...Cloud.limit).contains(p.count), raw.count == p.count*15 else { throw CocoaError(.fileReadCorruptFile) }
            p.id = UUID()
            p.name += " · Kopie"
            try FileManager.default.createDirectory(at: p.folder, withIntermediateDirectories: false)
            do {
                try raw.write(to: p.folder.appendingPathComponent("cloud.bin"))
                let points = try p.load()
                var bounds = Bounds()
                for point in points {
                    for i in 0..<3 where abs(point.p[i]) > 10000 || !point.p[i].isFinite { throw CocoaError(.fileReadCorruptFile) }
                    bounds.add(point.p)
                }
                p.extent = bounds
                if !points.contains(where: { p.crop.contains($0.p) }) || !bounds.contains(p.crop.low) || !bounds.contains(p.crop.high) { p.crop = bounds }
                try p.save()
            } catch {
                try? FileManager.default.removeItem(at: p.folder)
                throw error
            }
            return p.name + " wiederhergestellt"
        }
    }
}

struct BackupSettings: View {
    @ObservedObject var storage: Storage
    @State private var choosing = false
    @State private var importing = false
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { choosing = true } label: {
                        Label(storage.destination.isEmpty ? "Ordner auswählen" : storage.destination, systemImage: "folder.badge.gearshape")
                    }
                    Toggle("Automatisch sichern", isOn: $storage.automatic).disabled(storage.destination.isEmpty)
                } header: { Text("iCloud Drive oder Dateien") } footer: {
                    Text("Wähle einen privaten Ordner in iCloud Drive. Beim Speichern wird dort die Projektkopie inklusive Standort aktualisiert. Der Upload erfolgt über die Dateien-App. Lokale Originale bleiben erhalten.")
                }
                Section {
                    Button("Projekt aus Datei laden") { importing = true }
                } footer: {
                    Text("Wähle eine .raumscan-Datei. Sie wird als neues Projekt geladen. Einzelne Projekte kannst du über das Kontextmenü in der Übersicht sichern oder auslagern.")
                }
                if !storage.status.isEmpty { Text(storage.status) }
            }.navigationTitle("Sicherungen")
            .toolbar { Button("Fertig") { dismiss() } }
            .disabled(storage.working)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                do { try storage.choose(result.get()) } catch { storage.status = error.localizedDescription }
            }
            .background {
                Color.clear.fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                    do { storage.restore(try result.get()) } catch { storage.status = error.localizedDescription }
                }
            }
        }
    }
}
