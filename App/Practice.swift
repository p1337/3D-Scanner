import UIKit

/// This fixture only runs on an explicit library action. Nothing is injected
/// into a camera session. Loading it uses exactly the usual backup decoder.
enum Practice {
    static let title = "Orbit · Übungsprojekt"

    @MainActor static func open(reusing list: [Project]) async throws -> Project {
        if let current = list.first(where:{ $0.name==title && $0.labels?.contains("Simulation")==true }) {
            return current
        }
        guard let bytes = NSDataAsset(name:"Practice")?.data else { throw RecordIssue.missing }
        return try await Task.detached(priority:.userInitiated) {
            let fm = FileManager.default
            let file = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString+".raumscan")
            try bytes.write(to:file,options:.atomic)
            defer { try? fm.removeItem(at:file) }
            var p = try ProjectBackup.readArchive(file)
            do {
                p.name = title
                p.date = Date()
                try p.save()
                return p
            } catch {
                try? fm.removeItem(at:p.folder)
                throw error
            }
        }.value
    }
}
