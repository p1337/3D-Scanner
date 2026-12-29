import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Derived surfaces are replaceable, independent of the authoritative cloud
/// and camera frames. iOS may evict them at any time. All disk I/O runs on
/// worker queues. The lock also serializes offload and project deletion.
final class ModelCache: @unchecked Sendable {
    private let folder: URL
    private let budget: Int
    private let lock = NSLock()
    private let fm = FileManager.default
    static let shared = ModelCache(folder:FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0]
        .appendingPathComponent("RaumScanModels",isDirectory:true))

    init(folder: URL,budget: Int = 400_000_000) {
        self.folder = folder
        self.budget = budget
    }

    private func url(_ id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString).appendingPathExtension("rss")
    }

    // Selected frames and calibration never change within a saved scan. New
    // captures, imports, rescaling and filtering create fresh project IDs.
    // Still validate the packed cloud and every reconstruction option. A
    // rename, a survey, a new label or a favorite flag do not change geometry.
    private func fingerprint(_ project: Project) -> UInt32? {
        let cloud = project.folder.appendingPathComponent("cloud.bin")
        guard (1...Cloud.limit).contains(project.count),
              let data = try? Data(contentsOf:cloud,options:.mappedIfSafe), data.count == project.count*15 else { return nil }
        let crc = data.withUnsafeBytes { rsChecksum($0.baseAddress,Int32($0.count)) }
        var p = project
        p.name = String(crc)
        p.date = Date(timeIntervalSinceReferenceDate:0)
        p.location = nil
        p.relativeHeightChangeMeters = nil
        p.pressureKPa = nil
        p.magneticHeadingDegrees = nil
        p.headingAccuracyDegrees = nil
        p.labels = nil
        p.favorite = nil
        p.sections = nil
        p.measurements = nil
        p.flights = nil
        p.captureLog = nil
        p.versions = nil
        p.prints = nil
        p.selectedVersion = nil
        p.rootProjectID = nil
        p.parentProjectID = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let context = try? encoder.encode(p) else { return nil }
        return context.withUnsafeBytes { rsChecksum($0.baseAddress,Int32($0.count)) }
    }

    /// The caller takes exclusive ownership and must free the mesh.
    func fetch(_ project: Project) -> RSCachedSurface? {
        lock.lock()
        defer { lock.unlock() }
        let file = url(project.id)
        guard fm.fileExists(atPath:file.path), let token = fingerprint(project) else { return nil }
        let result = rsReadSurface(token,file.path)
        guard result.mesh.owner != nil else {
            try? fm.removeItem(at:file)
            return nil
        }
        try? fm.setAttributes([.modificationDate:Date()],ofItemAtPath:file.path)
        return result
    }

    @discardableResult
    func put(_ model: RSCachedSurface,project: Project) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !Task.isCancelled, let hash = fingerprint(project) else { return false }
        do {
            try fm.createDirectory(at:folder,withIntermediateDirectories:true)
            let free = try? fm.attributesOfFileSystem(forPath:folder.path)[.systemFreeSize] as? NSNumber
            if let bytes = free?.int64Value, bytes<800_000_000 { return false }
            let temp = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("partial")
            defer { try? fm.removeItem(at:temp) }
            guard rsStoreSurface(model,hash,temp.path)==1,!Task.isCancelled else { return false }
            let size = try temp.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            let file = url(project.id)
            guard size>0, size<=budget, fm.fileExists(atPath:project.folder.path),
                  rename(temp.path,file.path)==0 else { return false }
            try trim(keeping:file,size:size)
            return true
        } catch { return false }
    }

    func remove(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        try? fm.removeItem(at:url(id))
    }

    private func trim(keeping file: URL,size: Int) throws {
        let keys: Set<URLResourceKey> = [.fileSizeKey,.contentModificationDateKey,.isRegularFileKey]
        var others = [(url:URL,bytes:Int,modified:Date)]()
        for item in try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(keys)) {
            guard item.lastPathComponent != file.lastPathComponent,
                  let attrs = try? item.resourceValues(forKeys:keys),attrs.isRegularFile==true else { continue }
            if item.pathExtension == "partial" { try? fm.removeItem(at:item);continue }
            guard item.pathExtension == "rss" else { continue }
            others.append((item,attrs.fileSize ?? 0,attrs.contentModificationDate ?? .distantPast))
        }
        var remaining = budget-size
        for item in others.sorted(by:{$0.modified>$1.modified}) {
            if item.bytes<=remaining { remaining -= item.bytes }
            else { try? fm.removeItem(at:item.url) }
        }
    }
}
