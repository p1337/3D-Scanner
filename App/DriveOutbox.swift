import Foundation

/// A pending automatic copy is remembered by opaque identity only. Resuming
/// reads the latest saved data, never a stale in-memory draft or a path from
/// the backup. A new task supersedes older acknowledgements for the same scan.
struct DriveOutbox:Codable,Equatable {
    struct Request:Codable,Equatable {
        let projectID:UUID
        let revision:UUID
        let diagnostics:Bool
        func source() throws -> Project? {
            let folder=Project.root.appendingPathComponent(projectID.uuidString,isDirectory:true)
            let info:URLResourceValues
            do {info=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])}
            catch let error as CocoaError where error.code == .fileReadNoSuchFile {return nil}
            guard info.isDirectory==true,info.isSymbolicLink != true else {throw RecordIssue.corrupt}
            let file=folder.appendingPathComponent("project.json",isDirectory:false)
            let data=try FrameItem.checkedData(file,max:1_048_576)
            let value=try JSONDecoder().decode(Project.self,from:data)
            guard value.id==projectID,value.validVersions,value.captureLog?.valid != false else {
                throw RecordIssue.corrupt
            }
            return value
        }
    }

    private(set) var requests=[Request]()
    private static let key="driveOutbox1"

    static func read(from defaults:UserDefaults = .standard)->Self {
        guard let data=defaults.data(forKey:key),let state=try? JSONDecoder().decode(Self.self,from:data),
              Set(state.requests.map(\.projectID)).count==state.requests.count else {return Self()}
        return state
    }

    func persist(to defaults:UserDefaults = .standard) {
        if requests.isEmpty {defaults.removeObject(forKey:Self.key)}
        else if let bytes=try? JSONEncoder().encode(self) {defaults.set(bytes,forKey:Self.key)}
    }

    mutating func record(_ id:UUID,diagnostics:Bool)->Request {
        let request=Request(projectID:id,revision:UUID(),diagnostics:diagnostics)
        discard(id)
        requests.append(request)
        return request
    }
    mutating func discard(_ id:UUID) {requests.removeAll {$0.projectID==id}}
    @discardableResult
    mutating func finish(_ request:Request)->Bool {
        guard let at=requests.firstIndex(of:request) else {return false}
        requests.remove(at:at)
        return true
    }
    func pending(_ id:UUID)->Bool {requests.contains {$0.projectID==id}}
    func allows(_ request:Request,enabled:Bool,diagnostics:Bool)->DriveContents? {
        guard enabled,requests.contains(request) else {return nil}
        return diagnostics && request.diagnostics ? .development:.full
    }
    mutating func omitDiagnostics() {
        for i in requests.indices where requests[i].diagnostics {
            requests[i]=Request(projectID:requests[i].projectID,revision:UUID(),diagnostics:false)
        }
    }
}
