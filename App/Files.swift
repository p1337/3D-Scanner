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
        didSet {
            UserDefaults.standard.set(automatic, forKey:"auto")
            if !automatic { autoOffload = false }
        }
    }
    @Published var autoOffload = UserDefaults.standard.bool(forKey:"autoOffload") {
        didSet {
            UserDefaults.standard.set(autoOffload, forKey:"autoOffload")
            if !autoOffload { Self.pending = [] }
        }
    }
    private var running = 0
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
        running += 1
        working = true
        status = "Datei wird verarbeitet …"
        queue.async {
            let text: String
            do { text = try work() } catch { text = "Fehler · " + error.localizedDescription }
            DispatchQueue.main.async {
                self.status = text
                self.running -= 1
                self.working = self.running != 0
                self.generation += 1
            }
        }
    }
    private static let pendingKey = "pendingUploads"
    private static var pending: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey:pendingKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue),forKey:pendingKey) }
    }
    private static func withFolder(_ bookmark: Data, work: (URL) throws -> String) throws -> String {
        var stale = false
        let root = try URL(resolvingBookmarkData:bookmark,options:[.withoutUI],relativeTo:nil,bookmarkDataIsStale:&stale)
        guard !stale, root.startAccessingSecurityScopedResource() else { throw CocoaError(.fileWriteNoPermission) }
        defer { root.stopAccessingSecurityScopedResource() }
        return try work(root)
    }
    private static func filename(_ id: UUID) -> String { "RaumScan-\(id.uuidString).raumscan" }
    private static func confirmed(_ url: URL) throws -> Bool {
        let v = try url.resourceValues(forKeys:[.isUbiquitousItemKey,.ubiquitousItemIsUploadedKey,
                                               .ubiquitousItemIsUploadingKey,.ubiquitousItemUploadingErrorKey,
                                               .ubiquitousItemHasUnresolvedConflictsKey])
        return v.isUbiquitousItem == true && v.ubiquitousItemIsUploaded == true &&
            v.ubiquitousItemIsUploading != true && v.ubiquitousItemUploadingError == nil &&
            v.ubiquitousItemHasUnresolvedConflicts != true
    }

    /// Check the final destination and all project bytes while coordinating with
    /// the provider. A changed project or a file conflict preserves the local copy.
    private static func removeVerified(_ project: Project,backup: URL,requireCloud: Bool) throws -> Bool {
        var coordination: NSError?, result: Result<Bool,Error>?
        NSFileCoordinator().coordinate(readingItemAt:backup,options:[],error:&coordination) { file in
            result = Result {
                let cloud = FileManager.default.isUbiquitousItem(at:file)
                if requireCloud || cloud {
                    guard try confirmed(file) else { return false }
                }
                let metadata = project.folder.appendingPathComponent("project.json")
                let local = try JSONDecoder().decode(Project.self,from:Data(contentsOf:metadata))
                let remote = try ProjectBackup.readArchive(file,comparing:local)
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                guard local.id==project.id, try encoder.encode(local) == encoder.encode(remote) else {
                    throw RecordIssue.corrupt
                }
                try FileManager.default.removeItem(at:project.folder)
                ModelCache.shared.remove(project.id)
                return true
            }
        }
        if let coordination { throw coordination }
        return try result?.get() ?? false
    }

    func backup(_ project: Project, offload: Bool = false) {
        guard let bookmark = UserDefaults.standard.data(forKey:"folder") else {
            status = "Bitte zuerst einen Zielordner wählen."
            return
        }
        let auto = automatic && autoOffload && !offload
        perform {
            try Self.withFolder(bookmark) { root in
                let target = root.appendingPathComponent(Self.filename(project.id))
                let fm = FileManager.default
                let stage = root.appendingPathComponent(".RaumScan-"+UUID().uuidString+".tmp")
                defer { try? fm.removeItem(at:stage) }
                try ProjectBackup.write(project,to:stage)
                try ProjectBackup.readArchive(stage,comparing:project)
                var coordination: NSError?, failure: Error?
                NSFileCoordinator().coordinate(writingItemAt:target,options:.forReplacing,error:&coordination) { url in
                    do {
                        if fm.fileExists(atPath:url.path) {
                            _ = try fm.replaceItemAt(url,withItemAt:stage)
                        } else { try fm.moveItem(at:stage,to:url) }
                    } catch { failure = error }
                }
                if let error = coordination ?? (failure as NSError?) { throw error }
                Self.pending.remove(project.id.uuidString)
                if offload {
                    if try Self.removeVerified(project,backup:target,requireCloud:false) {
                        return project.name+" · ausgelagert"
                    }
                    Self.pending.insert(project.id.uuidString)
                    return "Bis zur iCloud-Bestätigung bleibt das Projekt auf diesem iPhone."
                }
                if auto {
                    guard fm.isUbiquitousItem(at:target) else {
                        return "Kopie gesichert. Automatisches Auslagern benötigt iCloud Drive."
                    }
                    Self.pending.insert(project.id.uuidString)
                    return project.name+" · Auslagern nach Upload beim nächsten Öffnen der Projekte"
                }
                return project.name+" · Sicherung geschrieben"
            }
        }
    }

    /// This runs only while the project list is locked. Never remove the scan
    /// being reviewed immediately after recording or editing.
    func checkUploads() {
        guard !working, !Self.pending.isEmpty,
              let data = UserDefaults.standard.data(forKey:"folder") else { return }
        perform {
            try Self.withFolder(data) { root in
                let projects = try Project.list()
                var finished = 0, changed = 0
                for token in Self.pending {
                    guard let project = projects.first(where: { $0.id.uuidString==token }) else {
                        Self.pending.remove(token)
                        continue
                    }
                    let file = root.appendingPathComponent(Self.filename(project.id))
                    do {
                        if try Self.confirmed(file), try Self.removeVerified(project,backup:file,requireCloud:true) {
                            Self.pending.remove(token)
                            finished += 1
                        }
                    } catch {
                        Self.pending.remove(token)
                        changed += 1
                    }
                }
                if changed > 0 { return "\(changed) Projekte lokal behalten. Bitte neu sichern." }
                return "\(finished) ausgelagert · \(Self.pending.count) warten auf iCloud"
            }
        }
    }

    func restore(_ url: URL) {
        perform {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            var coordination: NSError?, result: Result<Project,Error>?
            NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&coordination) { actual in
                result = Result { try ProjectBackup.readArchive(actual) }
            }
            if let coordination { throw coordination }
            guard let project = try result?.get() else { throw RecordIssue.corrupt }
            return project.name+" wiederhergestellt"
        }
    }

}

struct BackupSettings: View {
    @ObservedObject var storage: Storage
    @State private var choosing = false
    @State private var confirm = false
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
                    if storage.automatic {
                        Toggle("Nach iCloud-Upload auslagern",isOn:Binding(
                            get:{ storage.autoOffload },
                            set:{ if $0 { confirm = true } else { storage.autoOffload = false } }
                        ))
                    }
                } header: { Text("iCloud Drive oder Dateien") } footer: {
                    Text("Wähle einen privaten Ordner in iCloud Drive. Die Sicherung enthält alle Einzelbilder, Tiefendaten und gespeicherte Standortangaben. Bei automatischer Auslagerung wird die lokale Kopie erst nach bestätigtem Upload und erneutem Datenabgleich entfernt.")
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
            .confirmationDialog("Lokale Projekte nach Upload entfernen?",isPresented:$confirm) {
                Button("Auslagern aktivieren",role:.destructive) { storage.autoOffload = true }
            } message: {
                Text("Neu gesicherte Projekte werden beim nächsten Öffnen der Übersicht geprüft. Danach sind sie nur noch als .raumscan-Datei im gewählten iCloud-Ordner verfügbar. Mit „Projekt aus Datei laden“ kannst du sie zurückholen.")
            }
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
