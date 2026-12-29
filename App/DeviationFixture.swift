#if targetEnvironment(simulator) && DEBUG
import Foundation

extension Fixture {
    static func testDeviation(_ map:DeviationMap,project:Project) throws {
        let directory=Project.root.appendingPathComponent("export")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let data=try project.load()
        let fit=try DeviationMap.build(data,options:DeviationOptions(reference:.fit))
        let gradient=tan(map.measured.slope*Double.pi/180)
        guard abs(gradient-0.02)<0.00015,map.nearest(x:0.22,y:0.68)==nil,
              let bump=fit.nearest(x:0.65,y:0.39),abs(bump.d-0.042)<0.002 else {throw RecordIssue.corrupt}
        for (result,filename) in [(map,"Gefaelle"),(fit,"Ausgleich")] {
            for format in [DeviationMap.FileFormat.pdf,.csv,.e57] {
                let url=directory.appendingPathComponent(filename+"."+format.rawValue)
                try result.write(format,project:project,scale:0.05,to:url)
            }
        }
        try ProjectBackup.write(project,to:directory.appendingPathComponent("Gefaelle.raumscan"))
        Fixture.report("Deviation · \(map.included) points · \(map.cells.count) cells · \(gradient*100)% · patch \(bump.d*1000) mm")
    }
}
#endif
