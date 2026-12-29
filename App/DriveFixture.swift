#if targetEnvironment(simulator) && DEBUG
import Foundation
import ImageIO

extension Fixture {
    /// Exercise the same NSFileCoordinator and file replacement path as a
    /// Drive hand-off on a local folder. The simulator has no Google account.
    static func driveDemo() throws -> (Project,String) {
        let fm=FileManager.default
        var doc=try PracticeRoom.create()
        let folder=Project.root.appendingPathComponent("export",isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let sensor=try SensorReport(DiagnosticFixture.sample(),reason:.far,direct:true,needsMotion:false,
                                    now:6,includeHistory:true)
        let values=try DrivePackage.sensor(sensor)
        defer {values.remove()}
        let saved=folder.appendingPathComponent("Sensor.json")
        try fm.copyItem(at:values.files[0],to:saved)
        guard try JSONDecoder().decode(SensorReport.self,from:Data(contentsOf:saved)).readings.count==2
        else {throw RecordIssue.corrupt}
        var trace=CaptureLog(build:123,direct:false)
        for i in 0..<625 {
            trace.observe(seconds:Double(i)/5,tracked:i%35 != 0,dark:i%3==0,gray:false,lost:i%35==0)
            trace.integrated(ar:true,hot:false,empty:false,full:false,points:doc.count)
            trace.matched(samples:200,confirmed:158,retired:i%8==0 ? 1:0,pairs:240,overlap:0.72,
                          applied:i%3==0,before:0.014,after:0.003,shift:0.0075,turn:0.013)
        }
        doc.captureLog=trace
        doc.prepareVersions()
        try doc.save()
        let packet=try DrivePackage.prepare(doc,contents:.development)
        defer {packet.remove()}
        let pairs=try packet.destinations(in:folder,project:doc)
        guard pairs.count==3 else {throw RecordIssue.corrupt}
        do {
            try DriveWriter.save(packet,project:doc,in:folder) {false}
            throw RecordIssue.corrupt
        } catch is CancellationError {}
        guard !fm.fileExists(atPath:pairs[0].1.path) else {throw RecordIssue.corrupt}
        try DriveWriter.save(packet,project:doc,in:folder)
        // Replace real existing files and check that all updated bytes arrived.
        doc.name="Atelier · Test 2"
        trace.observe(seconds:150,tracked:false,dark:true,gray:true,lost:true)
        doc.captureLog=trace
        try doc.save()
        let next=try DrivePackage.prepare(doc,contents:.development)
        defer {next.remove()}
        try DriveWriter.save(next,project:doc,in:folder)
        for (src,dst) in try next.destinations(in:folder,project:doc) {
            guard fm.contentsEqual(atPath:src.path,andPath:dst.path) else {throw RecordIssue.corrupt}
        }
        let compact=try DrivePackage.prepare(doc,contents:.compact)
        defer {compact.remove()}
        guard compact.files.map(\.pathExtension)==["json","jpg","ply"],
              let cloud=compact.files.last else {throw RecordIssue.corrupt}
        let bundled=try compact.compactArchive()
        try fm.copyItem(at:bundled.files[0],to:folder.appendingPathComponent("Drive.zip"))
        let copy=folder.appendingPathComponent(cloud.lastPathComponent)
        try fm.copyItem(at:cloud,to:copy)
        let backups=try BackupEntry.list(folder)
        let log=try Data(contentsOf:pairs[1].1)
        guard backups.contains(where:{$0.name==doc.name}),
              try JSONDecoder().decode(DriveReport.self,from:log).capture==trace,
              !String(decoding:log,as:UTF8.self).contains("Atelier"),
              let source=CGImageSourceCreateWithURL(pairs[2].1 as CFURL,nil),
              let image=CGImageSourceCreateImageAtIndex(source,0,nil),image.width==1684,image.height==840 else {
            throw RecordIssue.corrupt
        }
        let loaded=try Storage.importFile(pairs[0].1)
        defer {try? fm.removeItem(at:loaded.folder)}
        guard loaded.captureLog==trace,loaded.count==doc.count,loaded.id != doc.id,
              try loaded.load().count==doc.count else {throw RecordIssue.corrupt}
        return (doc,"Files · coordinated create/replace verified · \(loaded.count) points restored as a copy · \(log.count) log bytes · 1684×840 JPEG")
    }
}
#endif
