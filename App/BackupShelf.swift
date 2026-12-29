import Foundation

/// A temporary inventory of a user-selected folder. Do not retain, index
/// or upload the project titles after leaving the view.
struct BackupEntry: Identifiable {
    enum Availability {
        case local, uploaded, transferring, remote, conflict, damaged, inaccessible
    }
    let id: String
    let name: String
    let date: Date?
    let size: Int?
    let points: Int?
    let images: Int?
    let available: Availability

    var canRestore: Bool { available != .damaged && available != .inaccessible && available != .conflict }

    static func isDocument(_ url:URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased()=="raumscan" && !url.lastPathComponent.hasPrefix(".")
    }

    /// Reject links and paths outside the chosen directory when reopening
    /// a selection. The URL itself never comes from archived metadata.
    static func file(_ id:String,in root:URL) throws -> URL {
        guard !id.isEmpty,!id.contains("/"),!id.contains("\0"),root.isFileURL else {throw RecordIssue.corrupt}
        let url=root.appendingPathComponent(id,isDirectory:false)
        guard isDocument(url),url.lastPathComponent==id else {throw RecordIssue.corrupt}
        let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        guard values.isSymbolicLink != true,values.isRegularFile==true else {throw RecordIssue.corrupt}
        return url
    }

    /// Removing the local folder must never remove its own backup. Resolve
    /// path components, including links, before checking the relationship.
    static func separate(_ destination:URL,from folder:URL) -> Bool {
        guard destination.isFileURL,folder.isFileURL else {return false}
        let a=destination.standardizedFileURL.resolvingSymlinksInPath().pathComponents.map{$0.lowercased()}
        let b=folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents.map{$0.lowercased()}
        return !a.starts(with:b)
    }

    static func list(_ root:URL,inspect:(URL)throws->Project = ProjectBackup.inspect) throws -> [BackupEntry] {
        let keys:Set<URLResourceKey>=[.isRegularFileKey,.isSymbolicLinkKey,.contentModificationDateKey,.fileSizeKey]
        let urls=try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:Array(keys),options:.skipsHiddenFiles)
        var entries=[BackupEntry]()
        for url in urls where isDocument(url) {
            if Task.isCancelled {throw CancellationError()}
            let file=url.lastPathComponent
            var state=Availability.local
            var project:Project?
            var size:Int?
            var date:Date?
            do {
                let v=try url.resourceValues(forKeys:keys)
                if v.isRegularFile != true || v.isSymbolicLink==true {continue}
                size=v.fileSize
                date=v.contentModificationDate
                #if os(iOS)
                if FileManager.default.isUbiquitousItem(at:url) {
                    let status=try url.resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey,.ubiquitousItemIsUploadedKey,
                           .ubiquitousItemIsUploadingKey,.ubiquitousItemHasUnresolvedConflictsKey,.ubiquitousItemUploadingErrorKey])
                    if status.ubiquitousItemHasUnresolvedConflicts==true {state = .conflict}
                    else if status.ubiquitousItemDownloadingStatus != .current {state = .remote}
                    else if status.ubiquitousItemIsUploaded==true && status.ubiquitousItemIsUploading != true &&
                                status.ubiquitousItemUploadingError==nil {state = .uploaded}
                    else {state = .transferring}
                }
                #endif
                if state != .remote && state != .conflict {
                    project=try inspect(url)
                }
            } catch is RecordIssue {state = .damaged}
              catch is DecodingError {state = .damaged}
              catch {state = .inaccessible}
            let fallback=url.deletingPathExtension().lastPathComponent
            entries.append(BackupEntry(id:file,name:project?.name ?? fallback,date:date,size:size,
                            points:project?.count,images:project.map{$0.frameCount ?? 0},available:state))
        }
        return entries.sorted {
            let a=$0.date ?? .distantPast,b=$1.date ?? .distantPast
            return a==b ? $0.id<$1.id : a>b
        }
    }
}
