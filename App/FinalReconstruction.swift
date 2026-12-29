import Foundation

/// One action from a fast preview to a reproducible project surface.
/// A handful of RGB-D photos may cover just a corner of a long scan.
/// Reject a partial fusion before editing, texturing or caching it.
enum FinalReconstruction {
    static func coverage(_ model:ScanModel,_ data:[Point]) throws -> Double {
        guard let vertices=model.mesh.vertices,let indices=model.mesh.indices,
              !data.isEmpty,model.pitch.isFinite,model.pitch>0 else {return 0}
        // Count only the vertices of actual faces and check metric distance.
        // Simply checking nearby coarse cells counts large holes as covered.
        let width=max(0.005,model.pitch*2.15),limit=width*width
        func cell(_ p:V) -> SIMD3<Int32> {
            SIMD3(Int32(floor(p.x/width)),Int32(floor(p.y/width)),Int32(floor(p.z/width)))
        }
        let n=Int(model.mesh.vertexCount),m=Int(model.mesh.indexCount)
        guard n>0,m>0,m%3==0 else {return 0}
        var first=[SIMD3<Int32>:Int32]()
        first.reserveCapacity(min(150_000,n/3))
        var next=[Int32](repeating:-2,count:n)
        for i in 0..<m {
            if i&0x3fff==0 {try Task.checkCancellation()}
            let j=Int(indices[i])
            guard j<n else {return 0}
            if next[j] != -2 {continue}
            let v=vertices[j]
            guard abs(v.x)<20000,abs(v.y)<20000,abs(v.z)<20000 else {return 0}
            next[j]=first.updateValue(Int32(j),forKey:cell(V(v.x,v.y,v.z))) ?? -1
        }
        func touches(_ point:V) -> Bool {
            let k=cell(point)
            func near(_ key:SIMD3<Int32>) -> Bool {
                var j=first[key] ?? -1
                while j>=0 {
                    let v=vertices[Int(j)]
                    let d=V(v.x,v.y,v.z)-point
                    if (d*d).sum()<=limit {return true}
                    j=next[Int(j)]
                }
                return false
            }
            if near(k) {return true}
            for z:Int32 in -1...1 {
                for y:Int32 in -1...1 {
                    for x:Int32 in -1...1 where x != 0 || y != 0 || z != 0 {
                        if near(k &+ SIMD3<Int32>(x,y,z)) {return true}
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
            if i&0x3ff==0 {try Task.checkCancellation()}
            if touches(p) {covered+=1}
        }
        return Double(covered)/Double(count)
    }

    static func build(_ project:Project,points:[Point],paint:Bool,quality:ModelQuality = .standard,
                      onGeometry:((ScanModel)->Void)?=nil,progress:@escaping (String,Double)->Void) throws -> ProcessedMesh {
        guard points.count>=3 else {throw ModelError.noSurface}
        let canFuse=project.cleanedGeometry != true && project.usedFrameCount>=2
        let support=canFuse && DepthFusion.canConfirm(project,points)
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
                        candidate=try ScanModel(fusing:points,project:project,quality:option,normalDistance:true,liveSupport:support) {p in
                            progress(label,base+span*0.56*p)
                        }
                    } catch let FusionIssue.budget(spacing) where (0.00001...10).contains(spacing) {
                        try Task.checkCancellation()
                        step=spacing
                        candidate=try ScanModel(fusing:points,project:project,quality:option,adjustedSpacing:spacing,normalDistance:true,liveSupport:support) {p in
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
                            normalDistance:source != nil ? true:nil,liveSupport:source != nil && support ? true:nil)
        let offset=canFuse ? 0.46:0.0
        return try plan.calculate(points:points,project:project,startingWith:source,onGeometry:onGeometry) {name,p in
            progress(name,offset+(0.97-offset)*p)
        }
    }
}
