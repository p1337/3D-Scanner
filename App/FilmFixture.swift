#if targetEnvironment(simulator) && DEBUG
import Foundation

extension Fixture {
    static func flight(_ project:Project,_ data:[Point]) async throws -> ScanModel {
        let path=try CameraPath.load(project)
        guard path.cuts==0,path.count==28,path.distance>2 else {throw RecordIssue.corrupt}
        let section=try ScanModel(fusing:data,project:project){_ in}
        let model=try ScanModel(painting:section,project:project){_ in}
        let dir=Project.root.appendingPathComponent("export")
        let manager=FileManager.default
        try manager.createDirectory(at:dir,withIntermediateDirectories:true)
        func render(_ width:Int,_ height:Int,_ frames:Int,_ range:FilmRange,_ name:String) async throws {
            let scene=try FilmScene(model:model,width:width,height:height)
            let url=try await Turntable.write(scene:scene,frames:frames,view:{ t in
                path.camera(fraction:range.position(t),aspect:Float(width)/Float(height),zoom:range.zoom)
            },progress:{_ in})
            try manager.copyItem(at:url,to:dir.appendingPathComponent(name+".mp4"))
        }
        try await render(1080,1440,240,FilmRange(),"Fahrt")
        try await render(640,360,60,FilmRange(start:0.11,end:0.61,reverse:true),"Rueckweg")
        return model
    }
}
#endif
