import SwiftUI
import UniformTypeIdentifiers

final class Storage: ObservableObject {
    @Published var status = ""
    @Published var working = false
    @Published var received:Project?
    @Published var openingError:String?
    @Published var incomingCount=0
    @Published var generation = 0
    @Published var destination = UserDefaults.standard.string(forKey: "folderName") ?? ""
    @Published var driveName=UserDefaults.standard.string(forKey:"driveName") ?? ""
    @Published var driveAuto=UserDefaults.standard.bool(forKey:"driveAuto") {
        didSet {
            UserDefaults.standard.set(driveAuto,forKey:"driveAuto")
            if !driveAuto {driveOutbox=DriveOutbox()}
        }
    }
    @Published var driveDevelopment=UserDefaults.standard.bool(forKey:"driveDevelopment") {
        didSet {
            UserDefaults.standard.set(driveDevelopment,forKey:"driveDevelopment")
            if !driveDevelopment {driveOutbox.omitDiagnostics()}
        }
    }
    @Published var driveStatus=""
    @Published private var driveOutbox=DriveOutbox.read() {
        didSet {driveOutbox.persist()}
    }
    @Published private var driveTasks=Set<UUID>()
    var driveBusy:Bool {!driveTasks.isEmpty}
    var drivePending:Int {driveOutbox.requests.count}
    func needsDrive(_ id:UUID)->Bool {driveOutbox.pending(id)}
    func forgetDrive(_ id:UUID) {driveOutbox.discard(id)}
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
    func chooseDrive(_ url:URL) throws {
        guard url.isFileURL,url.startAccessingSecurityScopedResource() else {throw CocoaError(.fileReadNoPermission)}
        defer {url.stopAccessingSecurityScopedResource()}
        let v=try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard v.isDirectory==true,v.isSymbolicLink != true else {throw CocoaError(.fileWriteNoPermission)}
        let bookmark=try url.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil)
        let defaults=UserDefaults.standard
        defaults.set(bookmark,forKey:"driveFolder")
        defaults.set(url.lastPathComponent,forKey:"driveName")
        driveName=url.lastPathComponent
        driveAuto=false
        driveDevelopment=false
        driveStatus="Ordner gewählt · "+driveName
    }

    func disconnectDrive() {
        driveAuto=false
        driveDevelopment=false
        driveName=""
        UserDefaults.standard.removeObject(forKey:"driveFolder")
        UserDefaults.standard.removeObject(forKey:"driveName")
        driveStatus="Ordner getrennt"
    }

    func backupIfEnabled(_ project:Project) {
        if automatic {backup(project)}
        if driveAuto {
            let item=driveOutbox.record(project.id,diagnostics:driveDevelopment)
            submit(item)
        }
    }

    /// Keep the collection and editor responsive during an automatic copy.
    /// The serial file queue still protects imports, exports and local deletes.
    func resumeDrive() {
        guard driveAuto else {
            if drivePending>0 {driveOutbox=DriveOutbox()}
            return
        }
        for item in driveOutbox.requests {submit(item)}
    }

    private func submit(_ item:DriveOutbox.Request) {
        guard driveAuto,!driveTasks.contains(item.revision),
              let bookmark=UserDefaults.standard.data(forKey:"driveFolder") else {return}
        let name=driveName
        driveTasks.insert(item.revision)
        driveStatus="Sicherung läuft …"
        queue.async {
            let defaults=UserDefaults.standard
            func selection()->DriveContents? {
                guard defaults.data(forKey:"driveFolder")==bookmark else {return nil}
                return DriveOutbox.read().allows(item,enabled:defaults.bool(forKey:"driveAuto"),
                                                diagnostics:defaults.bool(forKey:"driveDevelopment"))
            }
            let transfer=Result<String?,Error> {
                guard let contents=selection() else {return nil}
                guard let project=try item.source() else {return "Lokales Projekt nicht mehr vorhanden"}
                let packet=try DrivePackage.prepare(project,contents:contents)
                defer {packet.remove()}
                guard selection()==contents else {return nil}
                try Self.withFolder(bookmark) { folder in
                    try DriveWriter.save(packet,project:project,in:folder) {selection()==contents}
                }
                return "An „\(name)“ übergeben · Upload in Drive prüfen"
            }
            DispatchQueue.main.async {
                self.driveTasks.remove(item.revision)
                guard self.driveOutbox.requests.contains(item) else {return}
                switch transfer {
                case .success(let message):
                    guard let message else {return}
                    self.driveOutbox.finish(item)
                    self.driveStatus=message
                case .failure(let issue):
                    self.driveStatus="Sicherung ausstehend · "+issue.localizedDescription
                }
                if !self.working {self.status=self.driveStatus}
            }
        }
    }

    func saveToDrive(_ project:Project,contents:DriveContents) {
        guard let bookmark=UserDefaults.standard.data(forKey:"driveFolder") else {
            driveStatus="Bitte zuerst einen Ordner in Drive wählen."
            status=driveStatus
            return
        }
        let name=driveName
        driveStatus="Kopie vorbereiten …"
        perform(drive:true) {
            let packet=try DrivePackage.prepare(project,contents:contents)
            defer {packet.remove()}
            return try Self.withFolder(bookmark) { root in
                try DriveWriter.save(packet,project:project,in:root)
                return "An „\(name)“ übergeben · \(packet.files.count) " + (packet.files.count==1 ? "Datei":"Dateien")
            }
        }
    }

    func perform(drive:Bool=false,_ work: @escaping () throws -> String) {
        running += 1
        working = true
        status = "Datei wird verarbeitet …"
        queue.async {
            let text: String
            do { text = try work() } catch { text = "Fehler · " + error.localizedDescription }
            DispatchQueue.main.async {
                self.status = text
                if drive {self.driveStatus=text}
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
    private static func withFolder<T>(_ bookmark: Data, work: (URL) throws -> T) throws -> T {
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
                guard BackupEntry.separate(file,from:project.folder) else {throw RecordIssue.corrupt}
                let cloud = FileManager.default.isUbiquitousItem(at:file)
                if requireCloud || cloud {
                    guard try confirmed(file) else { return false }
                }
                let metadata = project.folder.appendingPathComponent("project.json")
                let before=try Data(contentsOf:metadata)
                let local = try JSONDecoder().decode(Project.self,from:before)
                try ProjectBackup.verifyMetadata(project,local)
                try ProjectBackup.readArchive(file,comparing:local)
                // The comparison may take a while for a large camera roll.
                // Recheck local edits and the provider state before removal.
                guard try Data(contentsOf:metadata)==before else {throw RecordIssue.corrupt}
                if requireCloud || cloud {
                    guard try confirmed(file) else {return false}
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
        if offload && needsDrive(project.id) {
            status="Drive-Sicherung ausstehend · unter Google Drive erneut versuchen"
            return
        }
        let auto = automatic && autoOffload && !offload
        perform {
            try Self.withFolder(bookmark) { root in
                let target = root.appendingPathComponent(Self.filename(project.id))
                guard BackupEntry.separate(target,from:project.folder) else {throw RecordIssue.corrupt}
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
                    if let id=UUID(uuidString:token),DriveOutbox.read().pending(id) {continue}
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

    private static func coordinated<T>(_ url:URL,read:(URL)throws->T) throws -> T {
        var coordination:NSError?,result:Result<T,Error>?
        NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&coordination) { actual in
            result=Result {try read(actual)}
        }
        if let coordination {throw coordination}
        guard let result else {throw RecordIssue.corrupt}
        return try result.get()
    }

    static func importFile(_ file:URL) throws -> Project {
        try coordinated(file) { actual in
            let v=try actual.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
            guard v.isRegularFile==true,v.isSymbolicLink != true else {throw RecordIssue.corrupt}
            let free=try Project.root.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity
            if let bytes=v.fileSize,let free,bytes>max(0,free-32*1024*1024) {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            return try ProjectBackup.readArchive(actual)
        }
    }

    func restore(_ url: URL,open:Bool=false,drive:Bool=false) {
        guard url.isFileURL, !open || BackupEntry.isDocument(url) else {return}
        let access = url.startAccessingSecurityScopedResource()
        if open {incomingCount+=1}
        perform(drive:drive) {
            defer {
                if access { url.stopAccessingSecurityScopedResource() }
                if open {DispatchQueue.main.async {self.incomingCount-=1}}
            }
            do {
                let project=try Self.importFile(url)
                if open {DispatchQueue.main.async {self.received=project}}
                return project.name+" wiederhergestellt"
            } catch {
                if open {DispatchQueue.main.async {self.openingError=error.localizedDescription}}
                throw error
            }
        }
    }

    func catalog(drive:Bool=false) async throws -> [BackupEntry] {
        guard let data=UserDefaults.standard.data(forKey:drive ? "driveFolder":"folder") else {throw CocoaError(.fileReadNoPermission)}
        let worker=Task.detached(priority:.userInitiated) {
            try Self.withFolder(data) { root in
                try BackupEntry.list(root) { url in
                    try Self.coordinated(url,read:ProjectBackup.inspect)
                }
            }
        }
        return try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
    }

    func restoreEntry(_ entry:BackupEntry,drive:Bool=false) {
        guard entry.canRestore,!working,let data=UserDefaults.standard.data(forKey:drive ? "driveFolder":"folder") else {return}
        perform(drive:drive) {
            try Self.withFolder(data) { root in
                let url=try BackupEntry.file(entry.id,in:root)
                if FileManager.default.isUbiquitousItem(at:url) {
                    let info=try url.resourceValues(forKeys:[.ubiquitousItemHasUnresolvedConflictsKey,.ubiquitousItemDownloadingStatusKey])
                    guard info.ubiquitousItemHasUnresolvedConflicts != true else {throw CocoaError(.fileReadUnknown)}
                    if info.ubiquitousItemDownloadingStatus != .current {
                        try FileManager.default.startDownloadingUbiquitousItem(at:url)
                    }
                }
                let project=try Self.importFile(url)
                return "Unter Projekte verfügbar · "+project.name
            }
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
                    NavigationLink {DriveSettings(storage:storage)} label:{
                        Label("Google Drive",systemImage:"externaldrive")
                    }
                }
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
                    if !storage.destination.isEmpty {
                        NavigationLink {
                            ShelfView(storage:storage)
                        } label: {Label("Gesicherte Projekte",systemImage:"tray.full")}
                    }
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
