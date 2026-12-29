import Foundation

@main
struct ClipCheck {
    static func main() throws {
        var b=Bounds()
        let pts=(0..<125).map {n in
            let p=ClipRegion.scene(V(Float(n%5),Float((n/5)%5),Float(n/25)))
            b.add(p)
            return Point(p:p,rgb:SIMD3(UInt8(n),22,14),view:0x03550000)
        }
        let base=ClipRegion(b)
        for side in ClipSide.allCases {
            var c=base
            c.side=side
            c.value=side.upper ? 3:1
            let mask=try c.classify(pts)
            precondition(mask.filter{$0==0}.count==25)
            for i in mask.indices {
                let v=ClipRegion.local(pts[i].p)[side.axis]
                precondition((mask[i]==0)==(side.upper ? v>3:v<1))
            }
            c.inverted=true
            let inverse=try c.classify(pts)
            precondition(zip(mask,inverse).allSatisfy{$0+$1==1})
        }
        var c=base
        c.kind = .sphere
        c.radius=1.01
        var edits=CloudSelection(pts)
        try edits.applyMask(c.classify(pts))
        precondition(edits.displayed.count==7)
        c.kind = .plane
        c.level=2.1
        try edits.applyMask(c.classify(edits.displayed))
        precondition(edits.displayed.count==1 && edits.displayed[0].p==V(2,3,-2))
        edits.undo()
        precondition(edits.displayed.count==7 && edits.displayed[3].view==pts[0].view)
        edits.undo()
        precondition(edits.removed==0)
        edits.redo()
        do {try edits.applyMask([1,1]);preconditionFailure()} catch CleaningProblem.invalid {}
        do {try edits.applyMask(Array(repeating:0,count:7));preconditionFailure()} catch CleaningProblem.empty {}
        precondition(edits.displayed.count==7)
        let project=Project(name:"Clip",extent:b,crop:b,count:pts.count,voxelSize:0.01,hasViewData:true)
        try project.save(pts)
        defer {try? FileManager.default.removeItem(at:project.folder)}
        let saved=try edits.save(project)
        defer {try? FileManager.default.removeItem(at:saved.folder)}
        let result=try saved.load()
        let original=try project.load()
        precondition(original.count==125 && result.count==7 && saved.cleanedGeometry==true)
        precondition(result.map(\.view)==edits.displayed.map(\.view) && saved.id != project.id)
        let surface=(0..<10201).map { n -> Point in
            let x=Float(n%101-50)/100,y=Float(n/101-50)/100
            return Point(p:V(x,y*0.16,-y),rgb:.zero)
        }
        try c.fit(surface,at:.zero,ray:V(0,-1,0),pitch:0.01,bounds:Bounds(low:V(repeating:-1),high:V(repeating:1)))
        precondition(c.normal.z>0.95 && c.keeps(V(0,0.2,0)) && !c.keeps(V(0,-0.1,0)))
        precondition(abs((c.normal*V(0,1,0.16)).sum())<0.0001)
        let a=BrushCamera(eye:.zero,horizontal:V(100,0,0),vertical:V(0,-100,0),forward:V(0,0,-1),
                          screen:SIMD2(200,100),ortho:false,depthTolerance:0.012,cull:true)
        let cloud=[V.zero,V(0,0,-1),V(0,0,-2),V(0,0,1),V(0.3,0,-1),V(0.3,0.25,-1),V(2,2,-1)].map{Point(p:$0,rgb:.zero)}
        func check(_ through:Bool,_ keep:Bool,_ expected:[UInt8]) throws {
            let paint=BrushStroke(camera:a,centers:[SIMD2(95,50),SIMD2(160,50)],radius:4,
                               through:through,keepPainted:keep)
            let selected=try paint.classify(cloud)
            precondition(selected==expected)
        }
        try check(false,false,[1,0,1,1,0,1,1])
        try check(true,false,[1,0,0,1,0,1,1])
        try check(true,true,[0,1,1,0,1,0,0])
        var ortho=a
        ortho.ortho=true
        let mapped=ortho.projected(Point(p:V(0.5,-0.25,-15),rgb:.zero))
        precondition(mapped==V(150,75,15))
        print("6 box faces in export axes · inside/outside · sphere · sloping plane · history · camera brush · occluded wall · original kept")
    }
}
