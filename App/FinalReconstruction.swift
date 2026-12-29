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

    static func build(_ project:Project,points:[Point],paint:Bool,
                      onGeometry:((ScanModel)->Void)?=nil,progress:@escaping (String,Double)->Void) throws -> ProcessedMesh {
        guard points.count>=3 else {throw ModelError.noSurface}
        let canFuse=project.cleanedGeometry != true && project.usedFrameCount>=2
        let photoLimit=paint && project.usedFrameCount>0 ? 64:0
        let edits=[MeshEdit(smooth:1)]
        var source:ScanModel?
        if canFuse {
            do {
                progress("Tiefenbilder verbinden",0)
                let candidate=try ScanModel(fusing:points,project:project) {p in
                    progress("Tiefenbilder verbinden",p*0.43)
                }
                progress("Abdeckung prüfen",0.44)
                if try coverage(candidate,points)>=0.83 {source=candidate}
            } catch is FusionIssue {
                // A valid scan with too little overlap can still be meshed.
            }
        }
        try Task.checkCancellation()
        let plan=MeshRecipe(fusion:source != nil,steps:edits,photos:photoLimit)
        let offset=canFuse ? 0.46:0.0
        return try plan.calculate(points:points,project:project,startingWith:source,onGeometry:onGeometry) {name,p in
            progress(name,offset+(0.97-offset)*p)
        }
    }
}
