import Foundation

func testModelCache(_ scratch: URL) throws {
    let fm = FileManager.default
    let folder = scratch.appendingPathComponent("SavedMeshes",isDirectory:true)
    let room = try PracticeRoom.create()
    defer { try? fm.removeItem(at:room.folder) }
    var points = try room.load()
    let positions = points.flatMap { [$0.p.x,$0.p.y,$0.p.z] }
    let colors = points.flatMap { [$0.rgb.x,$0.rgb.y,$0.rgb.z] }
    let mesh = buildSurface(positions,colors,Int32(points.count),0.03)
    precondition(mesh.owner != nil)
    defer { freeSurface(mesh) }
    let model = RSCachedSurface(mesh:mesh,fusedViews:0,photos:0,coverage:0)
    try testMesh(mesh,room:room)
    let cache = ModelCache(folder:folder)
    precondition(cache.fetch(room)==nil && cache.put(model,project:room))
    let url = folder.appendingPathComponent(room.id.uuidString+".rss")
    let bytes = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize!
    var edited = room
    edited.favorite = true
    edited.name = "Renamed"
    edited.labels = ["new"]
    edited.flights=[SavedFlight(name:"Route",samples:[ScanAxes(),ScanAxes(origin:V(2,0,-1))])]
    edited.measurements = [MeasureRecord(name:"points",marks:[.zero,V(1,2,3)],closed:false)]
    guard let old = cache.fetch(edited) else { throw RecordIssue.corrupt }
    precondition(old.mesh.indexCount==mesh.indexCount && old.mesh.pitch==mesh.pitch)
    freeSurface(old.mesh)
    edited.meshRecipe=MeshRecipe(steps:[MeshEdit(smooth:1)])
    precondition(cache.fetch(edited)==nil && cache.put(model,project:room))
    edited.meshRecipe=nil
    edited.crop.low.x+=0.1
    precondition(cache.fetch(edited)==nil && cache.put(model,project:room))
    edited = room
    edited.excludedFrames = [1]
    precondition(cache.fetch(edited)==nil && cache.put(model,project:room))
    points[0] = Point(p:points[0].p+V(0.001,0,0),rgb:points[0].rgb)
    try room.save(points)
    precondition(cache.fetch(room)==nil)
    let small = ModelCache(folder:folder,budget:bytes+1)
    precondition(small.put(model,project:room))
    var second = room
    second.id = UUID()
    try second.save(points)
    defer { try? fm.removeItem(at:second.folder) }
    precondition(small.put(model,project:second))
    precondition(small.fetch(room)==nil)
    guard let kept = small.fetch(second) else { throw RecordIssue.corrupt }
    freeSurface(kept.mesh)
    small.remove(second.id)
    precondition(small.fetch(second)==nil)
    try fm.removeItem(at:second.folder)
    precondition(!small.put(model,project:second))
    print("Reopened local mesh, retained after rename and measurements, invalidated after crop, selection or cloud change, bounded and removed")
}
