import Foundation

/// One action from a fast preview to a reproducible project surface.
/// A handful of RGB-D photos may cover just a corner of a long scan.
/// Reject a partial fusion before editing, texturing or caching it.
enum FinalReconstruction {
    static func coverage(_ model:ScanModel,_ data:[Point]) throws -> Double {
        guard let vertices=model.mesh.vertices,!data.isEmpty else {return 0}
        let width=max(0.006,model.pitch*3.5)
        func cell(_ p:V) -> SIMD3<Int32> {
            SIMD3(Int32(floor(p.x/width)),Int32(floor(p.y/width)),Int32(floor(p.z/width)))
        }
        var occupied=Set<SIMD3<Int32>>()
        let n=Int(model.mesh.vertexCount)
        occupied.reserveCapacity(min(200_000,n/3))
        for i in 0..<n {
            if i&0x3fff==0 {try Task.checkCancellation()}
            let v=vertices[i]
            guard abs(v.x)<20000,abs(v.y)<20000,abs(v.z)<20000 else {return 0}
            occupied.insert(cell(V(v.x,v.y,v.z)))
        }
        func touches(_ k:SIMD3<Int32>) -> Bool {
            if occupied.contains(k) {return true}
            for z:Int32 in -1...1 {
                for y:Int32 in -1...1 {
                    for x:Int32 in -1...1 {
                        if occupied.contains(k &+ SIMD3<Int32>(x,y,z)) {return true}
                    }
                }
            }
            return false
        }
        let count=min(12288,data.count)
        var covered=0
        for i in 0..<count {
            let p=data[i*data.count/count].p
            guard abs(p.x)<20000,abs(p.y)<20000,abs(p.z)<20000 else {return 0}
            if touches(cell(p)) {covered+=1}
        }
        return Double(covered)/Double(count)
    }

    static func build(_ project:Project,points:[Point],paint:Bool,quality:ModelQuality = .standard,
                      onGeometry:((ScanModel)->Void)?=nil,progress:@escaping (String,Double)->Void) throws -> ProcessedMesh {
        guard points.count>=3 else {throw ModelError.noSurface}
        let canFuse=project.cleanedGeometry != true && project.usedFrameCount>=2
        let photoLimit=paint && project.usedFrameCount>0 ? 64:0
        let edits=[MeshEdit(smooth:1)]
        var source:ScanModel?
        var chosen=quality
        var adjusted:Float?
        if canFuse {
            // A smaller voxel can leave gaps on thinly recorded areas or
            // exceed the surface limit. Retain the best *complete* result.
            let choices=ModelQuality.allCases.filter {$0.rawValue<=quality.rawValue}.reversed()
            for (i,option) in choices.enumerated() {
                try Task.checkCancellation()
                let base=0.46*Double(i)/Double(choices.count)
                let span=0.46/Double(choices.count)
                do {
                    let label=i==0 ? "Tiefenbilder verbinden":"Raster anpassen"
                    progress(label,base)
                    let candidate:ScanModel
                    var step:Float?
                    do {
                        candidate=try ScanModel(fusing:points,project:project,quality:option,normalDistance:true) {p in
                            progress(label,base+span*0.56*p)
                        }
                    } catch let FusionIssue.budget(spacing) where (0.00001...10).contains(spacing) {
                        try Task.checkCancellation()
                        step=spacing
                        candidate=try ScanModel(fusing:points,project:project,quality:option,adjustedSpacing:spacing,normalDistance:true) {p in
                            progress("Raster anpassen",base+span*(0.56+0.38*p))
                        }
                    }
                    progress("Abdeckung prüfen",base+span*0.95)
                    if try coverage(candidate,points)>=0.83 {
                        source=candidate
                        adjusted=step
                        chosen=option
                        break
                    }
                } catch is FusionIssue {
                    // With insufficient overlap the point cloud remains usable.
                }
            }
        }
        try Task.checkCancellation()
        let plan=MeshRecipe(fusion:source != nil,steps:edits,photos:photoLimit,
                            quality:chosen == .standard ? nil:chosen,adjustedSpacing:adjusted,
                            normalDistance:source != nil ? true:nil)
        let offset=canFuse ? 0.46:0.0
        return try plan.calculate(points:points,project:project,startingWith:source,onGeometry:onGeometry) {name,p in
            progress(name,offset+(0.97-offset)*p)
        }
    }
}
