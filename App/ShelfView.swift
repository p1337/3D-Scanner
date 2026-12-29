import SwiftUI

struct ShelfView:View {
    @ObservedObject var storage:Storage
    var drive=false
    @State private var items=[BackupEntry]()
    @State private var selection:BackupEntry?
    @State private var query=""
    @State private var loading=true
    @State private var problem:String?
    #if targetEnvironment(simulator) && DEBUG
    var fixture:[BackupEntry]?
    #endif

    private var filtered:[BackupEntry] {
        query.isEmpty ? items:items.filter{$0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)}
    }

    private func badge(_ state:BackupEntry.Availability) -> (String,String) {
        switch state {
        case .local:return ("In Dateien","doc")
        case .uploaded:return ("In iCloud gesichert","checkmark.icloud")
        case .transferring:return ("Upload prüfen","icloud.and.arrow.up")
        case .remote:return ("Aus iCloud laden","icloud.and.arrow.down")
        case .conflict:return ("Konflikt in Dateien klären","exclamationmark.icloud")
        case .damaged:return ("Beschädigter Dateikopf","exclamationmark.triangle")
        case .inaccessible:return ("Nicht lesbar","lock")
        }
    }

    private func row(_ value:BackupEntry) -> some View {
        let state=badge(value.available)
        return Button {
            selection=value
        } label: {
            HStack(spacing:14) {
                Image(systemName:state.1).font(.title2).frame(width:34)
                    .foregroundStyle(value.canRestore ? Color.accentColor:Color.orange)
                VStack(alignment:.leading,spacing:4) {
                    Text(value.name).font(.headline).lineLimit(2)
                    if let points=value.points,let frames=value.images {
                        Text("\(points.formatted()) Punkte · \(frames) Bilder").font(.subheadline)
                    }
                    HStack {
                        if let date=value.date {Text(date,format:.dateTime.day().month().year())}
                        if let size=value.size {Text(ByteCountFormatter.string(fromByteCount:Int64(size),countStyle:.file))}
                    }.font(.caption).foregroundStyle(.secondary)
                    Text(state.0).font(.caption.weight(.medium))
                        .foregroundStyle(value.canRestore ? Color.accentColor:Color.orange)
                }
                Spacer()
                if value.canRestore { Image(systemName:"arrow.down.circle.fill").foregroundStyle(Color.accentColor) }
            }.padding(.vertical,4).contentShape(Rectangle())
        }.disabled(!value.canRestore || storage.working).buttonStyle(.plain)
    }

    private func reload() async {
        loading=true
        defer {loading=false}
        #if targetEnvironment(simulator) && DEBUG
        if let fixture {items=fixture;return}
        #endif
        do {
            items=try await storage.catalog(drive:drive)
            problem=nil
        } catch is CancellationError {}
        catch {problem=error.localizedDescription}
    }

    var body:some View {
        List {
            if storage.working {ProgressView("Projekt wird geladen …")}
            else if !storage.status.isEmpty { Text(storage.status).font(.footnote) }
            if let problem {
                Text(problem).foregroundStyle(.orange)
                Text("Prüfe die Internetverbindung und die Freigabe des Zielordners in „Dateien“. Ziehe zum Aktualisieren nach unten.")
            } else if loading {
                ProgressView("Ordner wird gelesen …")
            } else if items.isEmpty {
                ContentUnavailableView("Keine Sicherungen",systemImage:"tray",
                    description:Text(drive ? "Öffne im Projekt „Teilen“ und wähle „Google Drive“.":"Zum Sichern in „Projekte“ einen Scan gedrückt halten und „Kopie sichern“ wählen."))
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text:query)
            } else {
                Section {
                    ForEach(filtered) { item in row(item) }
                } header: {
                    Text(drive ? storage.driveName:storage.destination)
                } footer: {
                    Text("Antippen und als neue Kopie laden. Beim Laden wird jedes Datenpaket geprüft. Die Datei im Zielordner bleibt unverändert.")
                }
            }
        }
        .navigationTitle("Gesicherte Projekte").navigationBarTitleDisplayMode(.inline)
        .searchable(text:$query,prompt:"Name oder Datei")
        .task(id:storage.generation) {await reload()}
        .refreshable {if !storage.working {await reload()}}
        .confirmationDialog("Als Kopie auf dem iPhone laden?",isPresented:Binding(
            get:{selection != nil},set:{if !$0 {selection=nil}}
        ),presenting:selection) { entry in
            Button("Projekt laden") {storage.restoreEntry(entry,drive:drive)}
        } message:{ entry in Text(entry.name+" · "+entry.id) }
    }
}
