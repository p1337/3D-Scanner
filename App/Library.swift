import SwiftUI

struct ProjectRow: View {
    let project: Project
    var body: some View {
        HStack(spacing:14) {
            ZStack {
                LinearGradient(colors:[.indigo.opacity(0.34),.purple.opacity(0.18)],startPoint:.topLeading,endPoint:.bottomTrailing)
                if (project.frameCount ?? 0)>0 {
                    PhotoView(url:project.frame(1).photo).scaledToFill()
                } else {
                    Image(systemName:project.radius == nil ? "square.split.bottomrightquarter" : "cube.transparent")
                        .font(.title2).foregroundStyle(Color.accentColor)
                }
            }.frame(width:64,height:74).clipShape(RoundedRectangle(cornerRadius:13))
            VStack(alignment:.leading,spacing:5) {
                HStack(spacing:6) {
                    if project.favorite == true { Image(systemName:"star.fill").foregroundStyle(.yellow).font(.caption) }
                    Text(project.name).font(.headline).lineLimit(2)
                }
                Text(project.date.formatted(date:.abbreviated,time:.shortened)).font(.caption).foregroundStyle(.secondary)
                HStack(spacing:9) {
                    Label(project.count.formatted(),systemImage:"cube.transparent")
                    if let n = project.frameCount,n>0 { Label(n.formatted(),systemImage:"photo.stack") }
                    if project.location != nil { Image(systemName:"location.fill") }
                }.lineLimit(1).minimumScaleFactor(0.8).font(.caption.monospacedDigit()).foregroundStyle(Color.accentColor)
                if let first = project.labels?.first { Label(first,systemImage:"tag").font(.caption).foregroundStyle(.secondary) }
            }
        }.padding(.vertical,4)
    }
}

struct Library: View {
    @EnvironmentObject var storage: Storage
    @Environment(\.dismiss) var dismiss
    @State private var settings = false
    @State private var showDrive=false
    @State private var pending: Project?
    @State private var removal: Project?
    @State private var driveProject:Project?
    @State private var search = ""
    @State private var projects = [Project]()
    @State private var error: String?
    @State private var favorites = false
    @State private var order = 0
    @State private var practice: Project?
    @State private var showingPractice = false
    @State private var preparing = false

    private func openPractice() { openExample(room:false) }

    private func openExample(room: Bool,floor:Bool = false) {
        guard !preparing, !storage.working else { return }
        preparing = true
        Task { @MainActor in
            defer { preparing = false }
            do {
                let demo: Project
                if floor {
                    if let current = projects.first(where:{ $0.name==PracticeFloor.title && $0.labels?.contains("Simulation")==true }) {
                        demo = current
                    } else { demo = try await Task.detached(priority:.userInitiated) { try PracticeFloor.create() }.value }
                } else if room {
                    if let current = projects.first(where:{ $0.name==PracticeRoom.title && $0.labels?.contains("Simulation")==true }) {
                        demo = current
                    } else { demo = try await Task.detached(priority:.userInitiated) { try PracticeRoom.create() }.value }
                } else { demo = try await Practice.open(reusing:projects) }
                practice = demo
                refresh()
                showingPractice = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private var practiceLink: some View {
        Button(action:openPractice) {
            HStack(spacing:12) {
                Image(systemName:"cube.fill").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment:.leading,spacing:4) {
                    Text("Ohne Kamera ausprobieren").font(.subheadline.bold())
                    Text("Orbit · 28 simulierte Ansichten")
                        .foregroundStyle(.secondary).font(.caption)
                }
                Spacer()
                if preparing { ProgressView() }
                else { Image(systemName:"chevron.right").font(.caption) }
            }.padding(.vertical,4)
        }.buttonStyle(.plain)
    }

    private var filtered: [Project] {
        let list = projects.filter { p in
            (!favorites || p.favorite == true) && (search.isEmpty || p.name.localizedCaseInsensitiveContains(search) ||
                (p.labels ?? []).contains(where:{ $0.localizedCaseInsensitiveContains(search) }))
        }
        switch order {
        case 1: return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case 2: return list.sorted { $0.count > $1.count }
        default: return list
        }
    }

    private func refresh() {
        do { projects = try Project.list(); error = nil } catch { self.error = error.localizedDescription }
    }
    private func toggle(_ item: Project) {
        var changed = item
        changed.favorite = !(item.favorite ?? false)
        do {
            try changed.save()
            refresh()
            storage.backupIfEnabled(changed)
        } catch { self.error = error.localizedDescription }
    }
    private func storeCopy(_ item:Project) {
        if storage.destination.isEmpty && !storage.driveName.isEmpty {driveProject=item}
        else if storage.destination.isEmpty {settings=true}
        else {storage.backup(item)}
    }
    private func remove(_ item: Project) {
        storage.forgetDrive(item.id)
        storage.perform {
            try FileManager.default.removeItem(at:item.folder)
            ModelCache.shared.remove(item.id)
            return "„\(item.name)“ vom iPhone entfernt"
        }
    }
    @ViewBuilder private func row(_ project: Project) -> some View {
        NavigationLink {
            Editor(project:project).environmentObject(storage)
        } label: { ProjectRow(project:project) }
        .swipeActions(edge:.leading) {
            Button { toggle(project) } label: {
                Label("Favorit",systemImage:project.favorite == true ? "star.slash" : "star")
            }.tint(.orange)
        }
        .swipeActions(edge:.trailing,allowsFullSwipe:false) {
            Button("Löschen",systemImage:"trash",role:.destructive) { removal = project }
            Button("Sichern",systemImage:"icloud.and.arrow.up") {
                storeCopy(project)
            }.tint(.blue)
        }
        .contextMenu {
            Button(project.favorite == true ? "Favorit entfernen" : "Als Favorit markieren",
                   systemImage:project.favorite == true ? "star.slash" : "star") { toggle(project) }
            Button("Google Drive",systemImage:"externaldrive") {driveProject=project}
            Button("Kopie sichern",systemImage:"icloud.and.arrow.up") {
                storeCopy(project)
            }
            Button("Auslagern",systemImage:"externaldrive") {
                if storage.destination.isEmpty { settings = true } else { pending = project }
            }
            Button("Lokal löschen",systemImage:"trash",role:.destructive) { removal = project }
        }
    }
    private var summary: some View {
        Section {
            HStack(spacing:14) {
                Image(systemName:"cube.transparent.fill").font(.largeTitle).foregroundStyle(Color.accentColor)
                VStack(alignment:.leading,spacing:4) {
                    Text("\(projects.count) Projekte").font(.headline)
                    Text("\(projects.reduce(0) { $0 + $1.count }.formatted()) Punkte")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                Button {showDrive=true} label:{
                    Text("Google Drive").font(.subheadline.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .padding(.horizontal,10).frame(minHeight:44)
                        .background(Color.accentColor.opacity(0.12),in:Capsule())
                }.buttonStyle(.borderless)
                 .accessibilityIdentifier("projects.drive")
            }
            if storage.working { ProgressView(storage.status).font(.footnote) }
            else if storage.driveBusy {ProgressView("Drive · \(storage.drivePending)").font(.footnote)}
            else if storage.drivePending>0 {
                Button {storage.resumeDrive()} label:{
                    Label("Drive · \(storage.drivePending) ausstehend",systemImage:"arrow.clockwise")
                }.font(.footnote).buttonStyle(.borderless)
            }
            else if !storage.status.isEmpty { Text(storage.status).font(.footnote) }
        }.listRowBackground(LinearGradient(colors:[.purple.opacity(0.27),.indigo.opacity(0.2)],startPoint:.leading,endPoint:.trailing))
    }
    var body: some View {
        NavigationStack {
            List {
                summary
                if let error { Text(error).foregroundStyle(.orange) }
                if projects.isEmpty {
                    practiceLink
                    Button("Atelier · 18,72 m² Übungsraum",systemImage:"square.split.2x2") { openExample(room:true) }
                    Button("Gefälle · Übungsfläche",systemImage:"square.grid.3x3") { openExample(room:false,floor:true) }
                    ContentUnavailableView("Erster Scan",systemImage:"viewfinder.circle",
                        description:Text("Objekt anvisieren und langsam umrunden. Der Scanstart bleibt als Bezug gespeichert."))
                } else if filtered.isEmpty {
                    ContentUnavailableView("Keine Treffer",systemImage:"magnifyingglass",description:Text("Prüfe Suche und Favoritenfilter."))
                } else {
                    Section(favorites ? "Favoriten" : "Auf diesem iPhone") {
                        ForEach(filtered) { item in row(item) }
                    }
                }
            }
            .disabled(storage.working || preparing)
            .navigationDestination(isPresented:$showingPractice) {
                if let practice { Editor(project:practice).environmentObject(storage) }
            }
            .navigationTitle("Projekte")
            .searchable(text:$search,prompt:"Name oder Suchbegriff")
            .toolbar {
                Button("Sicherungen",systemImage:"folder.badge.gearshape") { settings = true }
                    .disabled(storage.working).accessibilityIdentifier("projects.backups")
                Menu {
                    Button("Übungsprojekt öffnen",systemImage:"cube.fill",action:openPractice)
                        .disabled(storage.working || preparing)
                    Button("Übungsraum öffnen",systemImage:"square.split.2x2") { openExample(room:true) }
                        .disabled(storage.working || preparing)
                    Button("Übungsfläche öffnen",systemImage:"square.grid.3x3") { openExample(room:false,floor:true) }
                        .disabled(storage.working || preparing)
                    Toggle("Nur Favoriten",isOn:$favorites)
                    Picker("Sortieren",selection:$order) {
                        Text("Neueste zuerst").tag(0)
                        Text("Name").tag(1)
                        Text("Punktanzahl").tag(2)
                    }
                } label: {
                    Image(systemName:favorites ? "star.fill" : "line.3.horizontal.decrease.circle")
                }.accessibilityLabel("Sortieren und filtern")
            }
            .sheet(isPresented:$showDrive) {
                NavigationStack {
                    DriveProjects(storage:storage)
                        .toolbar {
                            ToolbarItem(placement:.cancellationAction) {
                                Button("Fertig") {showDrive=false}.accessibilityIdentifier("projects.closeDrive")
                            }
                            ToolbarItem(placement:.topBarTrailing) {
                                NavigationLink {DriveSettings(storage:storage,chooseScan:false)} label:{
                                    Label("Drive-Einstellungen",systemImage:"gearshape")
                                }.accessibilityIdentifier("projects.driveOptions")
                            }
                        }
                }
            }
            .sheet(item:$driveProject) {item in DriveSheet(storage:storage,project:item)}
            .sheet(isPresented:$settings) { BackupSettings(storage:storage) }
            .onChange(of:storage.generation) { refresh() }
            .confirmationDialog("Projekt auslagern?",isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }),presenting:pending) { project in
                Button("Sichern und lokal entfernen",role:.destructive) { storage.backup(project,offload:true) }
            } message: { project in
                Text("„\(project.name)“ wird im Ordner „\(storage.destination)“ gesichert und nach dem Datenabgleich lokal entfernt. Für iCloud Drive muss der Upload bestätigt sein. Bei anderen Diensten prüft die App nur die Datei vor Ort.")
            }
            .alert("Lokales Projekt löschen?",isPresented:Binding(get:{ removal != nil },set:{ if !$0 { removal = nil } }),presenting:removal) { item in
                Button("Abbrechen",role:.cancel) {}
                Button("Löschen",role:.destructive) { remove(item) }
            } message: { item in
                if storage.needsDrive(item.id) {
                    Text("Für „\(item.name)“ steht noch eine Drive-Sicherung aus. Beim Löschen kann diese Kopie verloren gehen.")
                } else {
                    Text("„\(item.name)“ mit allen Messungen und Bildern wird vom iPhone entfernt. Externe Sicherungen bleiben erhalten.")
                }
            }
            .onAppear { refresh(); storage.checkUploads() }
            .safeAreaInset(edge:.bottom) {
                Button { dismiss() } label: {
                    Label("Zur Kamera",systemImage:"plus.viewfinder").frame(maxWidth:.infinity)
                }.primaryControl().controlSize(.large).padding().background(.bar)
            }
        }
    }
}
