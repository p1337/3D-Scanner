import SwiftUI
import UniformTypeIdentifiers

/// The provider retains the Google sign-in. Scope is limited to the folder
/// the user authorized in Files. A local hand-off is not an upload receipt.
enum DriveWriter {
    static func save(_ packet:DrivePackage,project:Project,in root:URL,
                     allowed:@escaping ()->Bool = {true})throws {
        let pairs=try packet.destinations(in:root,project:project)
        let fm=FileManager.default
        for (file,target) in pairs {
            try Task.checkCancellation()
            guard allowed() else {throw CancellationError()}
            var coordination:NSError?,failure:Error?
            NSFileCoordinator().coordinate(writingItemAt:target,options:.forReplacing,error:&coordination) { url in
                do {
                    guard allowed() else {throw CancellationError()}
                    guard url.isFileURL,BackupEntry.separate(url,from:project.folder),
                          (try? fm.destinationOfSymbolicLink(atPath:url.path))==nil else {throw RecordIssue.corrupt}
                    if fm.fileExists(atPath:url.path) {
                        let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                        guard values.isRegularFile==true,values.isSymbolicLink != true else {throw RecordIssue.corrupt}
                        let staging=try fm.url(for:.itemReplacementDirectory,in:.userDomainMask,
                                               appropriateFor:url,create:true)
                        defer {try? fm.removeItem(at:staging)}
                        let next=staging.appendingPathComponent(file.lastPathComponent)
                        try fm.copyItem(at:file,to:next)
                        _=try fm.replaceItemAt(url,withItemAt:next)
                    } else {try fm.copyItem(at:file,to:url)}
                } catch {failure=error}
            }
            if let coordination {throw coordination}
            if let failure {throw failure}
        }
    }
}

/// Single-scan handoff works without permission to a persistent folder.
/// Read project metadata only. Large photos and depth maps stay on disk
/// until the user picks both a scan and the content to send.
struct DriveProjects:View {
    @ObservedObject var storage:Storage
    @State private var items:[Project]?
    @State private var chosen:Project?
    @State private var query=""
    @State private var problem:String?
    var body:some View {
        List {
            if let items {
                let matches=items.filter {query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) ||
                    ($0.labels ?? []).contains(where:{$0.localizedCaseInsensitiveContains(query)})}
                if items.isEmpty {
                    ContentUnavailableView("Keine lokalen Scans",systemImage:"viewfinder")
                } else if matches.isEmpty {
                    ContentUnavailableView.search(text:query)
                } else {
                    Section("Scan auswählen") {
                        ForEach(matches) {doc in
                            Button {chosen=doc} label:{
                                HStack {
                                    ProjectRow(project:doc)
                                    Spacer(minLength:4)
                                    Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                             .accessibilityIdentifier("drive.scan")
                        }
                    }
                }
            } else if let problem {Text(problem)}
            else {ProgressView()}
        }
        .searchable(text:$query,prompt:"Name oder Suchbegriff")
        .navigationTitle("Google Drive")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(storage.working)
        .task(id:storage.generation) {
            do {
                let local=try await Task.detached(priority:.userInitiated) {try Project.list()}.value
                try Task.checkCancellation()
                items=local
                problem=nil
                #if targetEnvironment(simulator) && DEBUG
                if Fixture.mode=="driveProjects",!local.isEmpty {
                    Fixture.report("Drive project picker · \(local.count) local projects")
                }
                #endif
            } catch is CancellationError {} catch {items=nil;problem=error.localizedDescription}
        }
        .sheet(item:$chosen) {doc in
            DriveSheet(storage:storage,project:doc)
        }
    }
}

struct DriveSettings:View {
    @ObservedObject var storage:Storage
    var chooseScan=true
    @State private var choosing=false
    @State private var showNotice=false
    @State private var importing=false
    @AppStorage("captureDiagnostics") private var capture=true
    var body:some View {
        Form {
            Section {
                if chooseScan {
                    NavigationLink {DriveProjects(storage:storage)} label:{
                        Label("Scan sichern",systemImage:"square.and.arrow.up")
                    }.accessibilityIdentifier("drive.pickProject")
                }
                Button {importing=true} label:{
                    Label("Projekt aus Drive laden",systemImage:"square.and.arrow.down")
                }.accessibilityIdentifier("drive.import")
            }
            Section {
                Button {choosing=true} label:{
                    Label(storage.driveName.isEmpty ? "Ordner in Drive auswählen":storage.driveName,
                          systemImage:"folder.badge.gearshape")
                }.accessibilityIdentifier("drive.chooseFolder")
                if !storage.driveName.isEmpty {
                    Toggle("Automatisch sichern",isOn:Binding(
                        get:{storage.driveAuto},
                        set:{ enabled in
                            if enabled {showNotice=true} else {storage.driveAuto=false}
                        }))
                    if storage.driveAuto {Toggle("Diagnose und Ansicht",isOn:$storage.driveDevelopment)}
                    if storage.drivePending>0 {
                        if storage.driveBusy {ProgressView("Sicherung läuft …")}
                        else {
                            Button {storage.resumeDrive()} label:{
                                Label("Erneut versuchen (\(storage.drivePending))",systemImage:"arrow.clockwise")
                            }.accessibilityIdentifier("drive.retry")
                        }
                    }
                    NavigationLink {ShelfView(storage:storage,drive:true)} label:{
                        Label("Gesicherte Projekte",systemImage:"tray.full")
                    }
                    Button("Ordner trennen",role:.destructive) {storage.disconnectDrive()}
                }
            } footer:{
                if storage.driveName.isEmpty {
                    Text("Für automatische Sicherungen Drive in „Dateien“ aktivieren. Wenn die Ordnerwahl gesperrt ist, kannst du einzelne Scans über die Drive-App sichern.")
                } else {
                    Text("Die App behält lokale Projekte. Prüfe den Upload in Drive. Die Diagnose ergänzt Protokoll und Modellansicht, bei großen Scans auch die sichtbare Punktwolke.")
                }
            }
            Section {
                Toggle("Lokale Messstatistik",isOn:$capture)
            } footer:{
                Text("Erfasst bei neuen Scans Tracking, Punktkorrektur und Messausfälle. Ohne GPS, Namen oder Fotos.")
            }
            if storage.working {ProgressView("Dateien prüfen …")}
            else if !storage.driveStatus.isEmpty {Text(storage.driveStatus).font(.footnote)}
        }
        .navigationTitle("Google Drive").navigationBarTitleDisplayMode(.inline)
        .disabled(storage.working || storage.driveBusy)
        .confirmationDialog("Neue Scans und Änderungen automatisch sichern?",isPresented:$showNotice,titleVisibility:.visible) {
            Button("In „\(storage.driveName)“ sichern") {storage.driveAuto=true}
        } message:{
            Text("Enthält Originalbilder, Tiefendaten und ggf. Standort. Die aktuelle Kopie wird ersetzt. Bei Unterbrechung versucht RaumScan die Übergabe beim nächsten Öffnen erneut.")
        }
        .fileImporter(isPresented:$choosing,allowedContentTypes:[.folder]) { result in
            do {try storage.chooseDrive(result.get())} catch {storage.driveStatus=error.localizedDescription}
        }
        .background {
            Color.clear.fileImporter(isPresented:$importing,allowedContentTypes:[.data]) {result in
                do {storage.restore(try result.get(),drive:true)} catch {storage.driveStatus=error.localizedDescription}
            }
        }
    }
}

private struct DrivePicker:UIViewControllerRepresentable {
    let packet:DrivePackage
    let finish:(Bool)->Void
    class Coordinator:NSObject,UIDocumentPickerDelegate {
        let finish:(Bool)->Void
        init(_ finish:@escaping (Bool)->Void) {self.finish=finish}
        func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) {
            finish(!urls.isEmpty)
        }
        func documentPickerWasCancelled(_ controller:UIDocumentPickerViewController) {finish(false)}
    }
    func makeCoordinator()->Coordinator {Coordinator(finish)}
    func makeUIViewController(context:Context)->UIDocumentPickerViewController {
        let picker=UIDocumentPickerViewController(forExporting:packet.files,asCopy:true)
        picker.delegate=context.coordinator
        return picker
    }
    func updateUIViewController(_ controller:UIDocumentPickerViewController,context:Context) {}
}

struct DriveShare:UIViewControllerRepresentable {
    let packet:DrivePackage
    let finish:(Bool)->Void
    func makeUIViewController(context:Context)->UIActivityViewController {
        let sheet=UIActivityViewController(activityItems:packet.files,applicationActivities:nil)
        sheet.completionWithItemsHandler={_,completed,_,error in
            DispatchQueue.main.async {finish(completed && error==nil)}
        }
        return sheet
    }
    func updateUIViewController(_ controller:UIActivityViewController,context:Context) {}
}

struct DriveSheet:View {
    @ObservedObject var storage:Storage
    let project:Project
    @Environment(\.dismiss) private var dismiss
    @State private var contents=DriveContents.development
    @State private var preparing=false
    @State private var packet:DrivePackage?
    @State private var staged:DrivePackage?
    @State private var viaApp=false
    @State private var result=""
    @State private var progress:Task<Void,Never>?
    private var detail:String {
        switch contents {
        case .full:return "Alle Originalbilder, Tiefen, Bearbeitungen und ggf. Standortdaten."
        case .development:return "Vollständiges Projekt mit Originalbildern und ggf. Standort, dazu Protokoll und Modellansicht. Über 150 MB zusätzlich eine PLY-Punktwolke."
        case .compact:return "Ausschnitt, zwei Ansichten und Protokoll. Als ZIP an Drive oder einzeln in Dateien. Ohne Originalfotos oder GPS."
        case .log:return "Nur Messstatistik und Modellwerte. Ohne Bilder, Messpunkte, Namen oder GPS."
        }
    }
    @MainActor private func prepare(viaApp:Bool) {
        guard !preparing,packet==nil else {return}
        self.viaApp=viaApp
        preparing=true
        result=""
        let data=project,selection=contents,combine=viaApp && contents == .compact
        progress=Task { @MainActor in
            defer {preparing=false;progress=nil}
            let job=Task.detached(priority:.userInitiated) {try DrivePackage.prepare(data,contents:selection,singlePacket:combine)}
            do {
                let ready=try await withTaskCancellationHandler(operation:{try await job.value},onCancel:{job.cancel()})
                if Task.isCancelled {ready.remove();return}
                staged=ready
                packet=ready
            } catch is CancellationError {} catch {result=error.localizedDescription}
        }
    }
    private func done(_ success:Bool) {
        result=success ? "Übergeben · Upload in Drive prüfen":"Keine Übergabe bestätigt"
        packet=nil
    }
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Text(project.name).font(.headline).lineLimit(2)
                        .accessibilityIdentifier("drive.projectName")
                    Picker("Inhalt",selection:$contents) {
                        ForEach(DriveContents.allCases,id:\.self) { item in Text(item.title).tag(item) }
                    }
                } footer:{Text(detail)}
                if !storage.driveName.isEmpty {
                    Section {
                        Button {
                            result=""
                            storage.saveToDrive(project,contents:contents)
                        } label:{
                            Label("In „\(storage.driveName)“ sichern",systemImage:"folder.badge.plus")
                        }.disabled(storage.driveBusy)
                        if storage.driveBusy {ProgressView("Sicherung läuft …")}
                        else if !storage.driveStatus.isEmpty {Text(storage.driveStatus).font(.footnote)}
                    }
                }
                Section {
                    Button {prepare(viaApp:true)} label:{
                        Label("An Drive-App übergeben",systemImage:"square.and.arrow.up")
                    }.accessibilityIdentifier("drive.share")
                    Button {prepare(viaApp:false)} label:{
                        Label("In Dateien sichern",systemImage:"folder")
                    }
                } footer:{Text("Im nächsten Schritt Google Drive und einen privaten Zielordner wählen.")}
                if preparing {ProgressView("Kopie prüfen …")}
                else if !result.isEmpty {Text(result).font(.footnote)}
                NavigationLink {DriveSettings(storage:storage,chooseScan:false)} label:{
                    Label("Automatische Sicherung",systemImage:"arrow.triangle.2.circlepath")
                }
            }
            .disabled(preparing || storage.working)
            .navigationTitle("Google Drive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {ToolbarItem(placement:.cancellationAction) {
                Button(preparing ? "Abbrechen":"Fertig") {progress?.cancel();dismiss()}
                    .accessibilityIdentifier("drive.done")
            }}
        }
        .onDisappear {progress?.cancel()}
        .sheet(item:$packet,onDismiss:{staged?.remove();staged=nil}) { value in
            Group {
                if viaApp {DriveShare(packet:value,finish:done)}
                else {DrivePicker(packet:value,finish:done)}
            }
        }
        .presentationDetents([.large])
    }
}
