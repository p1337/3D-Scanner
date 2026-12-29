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

    static func studio(_ project:Project,_ data:[Point]) async throws -> ScanModel {
        let path=try CameraPath.load(project)
        let base=try ScanModel(fusing:data,project:project){_ in}
        let model=try ScanModel(painting:base,project:project){_ in}
        let dir=Project.root.appendingPathComponent("export")
        let manager=FileManager.default
        try manager.createDirectory(at:dir,withIntermediateDirectories:true)
        let step=dir.appendingPathComponent("movie-progress.txt")
        try "prepare".write(to:step,atomically:true,encoding:.utf8)
        let preview=try FilmScene(model:model,width:768,height:432)
        func one(_ object:ScanModel,_ edit:FilmSettings,_ name:String,_ custom:DirectorPath?=nil) async throws {
            let recipe=FilmPlan(edit:edit,bounds:object.extent,pitch:object.pitch,origin:.zero,path:path,custom:custom)
            let size=edit.size
            try "\(name) \(size.width) x \(size.height)".write(to:step,atomically:true,encoding:.utf8)
            let scene=try FilmScene(model:object,width:size.width,height:size.height,sharing:preview)
            let url=try await Turntable.write(scene:scene,frames:edit.frames,view:nil,film:recipe) {t in
                try? "\(name) \(Int(t*100))%".write(to:step,atomically:true,encoding:.utf8)
            }
            let target=dir.appendingPathComponent(name+".mp4")
            if manager.fileExists(atPath:target.path) {try manager.removeItem(at:target)}
            try manager.moveItem(at:url,to:target)
        }
        var failed=[String]()
        func render(_ object:ScanModel,_ edit:FilmSettings,_ name:String,_ custom:DirectorPath?=nil) async {
            do {
                try await one(object,edit,name,custom)
            } catch {
                let latest=(try? String(contentsOf:step,encoding:.utf8)) ?? name
                failed.append("\(latest) · \(error) · \((error as NSError).userInfo)")
            }
        }
        var settings=FilmSettings()
        settings.duration=2;settings.quality = .uhd
        settings.normalFade=true;settings.stamp=true
        settings.background=V(0.06,0.12,0.21)
        settings.bounce=true
        await render(model,settings,"Drehung-4K")
        settings.choose(.arc)
        settings.quality = .hd;settings.shape = .square
        settings.sweep=86;settings.normalFade=false;settings.stamp=false
        settings.duration=3
        await render(model,settings,"Bogen-HD")
        let orbit=FilmPlan(edit:settings,bounds:model.extent,pitch:model.pitch,origin:.zero)
        let positions=(0...60).map{orbit.sample(Double($0)/120).camera.attitude}
        let flight=SavedFlight(name:"Regie",samples:positions)
        let saved=try project.storingFlights([flight])
        let doc=try JSONDecoder().decode(Project.self,from:Data(contentsOf:saved.folder.appendingPathComponent("project.json")))
        guard let restored=doc.flights?.first,restored==flight else {throw RecordIssue.corrupt}
        let director=try DirectorPath(restored)
        settings.choose(.path)
        settings.field=50
        settings.quality = .standard;settings.shape = .upright
        settings.reverse=true;settings.duration=2
        await render(model,settings,"Eigene-Fahrt",director)
        settings.choose(.path)
        settings.quality = .hd;settings.shape = .portrait
        settings.field=68
        settings.trim=FilmRange(start:0.03,end:0.78)
        await render(model,settings,"Scanweg-HD")
        settings.choose(.panorama)
        settings.quality = .standard;settings.shape = .wide
        let room=try ScanModel(PracticeRoom.points(),voxel:0.023)
        await render(room,settings,"Panorama")
        if !failed.isEmpty {
            try failed.joined(separator:"\n").write(to:step,atomically:true,encoding:.utf8)
            throw RecordIssue.corrupt
        }
        try? manager.removeItem(at:step)
        return model
    }
}
#endif
