import Foundation

var cloud = Cloud()
cloud.radius = 1
cloud.target = V(0,0,-1)
cloud.insert(V(0,0,-1), color: SIMD3(255,0,1))
cloud.insert(V(0.001,0,-1), color: SIMD3(0,0,0))
cloud.insert(V(0,0,-4), color: SIMD3(0,0,0))
cloud.insert(V(0.5,0.25,-1), color: SIMD3(0,255,1))
precondition(cloud.points.count == 2)
var project = Project(name: "Test", extent: cloud.extent, crop: cloud.extent, count: 2)
defer { try? FileManager.default.removeItem(at: project.folder) }
try project.save(cloud.points)
let back = try project.load()
precondition(back.count == 2 && back[1].p == cloud.points[1].p && back[0].rgb.x == 255)
project.crop.low.x = 0.2
try project.save()
let pts = try String(contentsOf: project.export(back, ply: false), encoding: .utf8)
precondition(pts == "1\n0.5 1.0 0.25 0 0 255 1\n")
let ply = try String(contentsOf: project.export(back, ply: true), encoding: .utf8)
precondition(ply.contains("element vertex 1\n") && ply.hasSuffix("end_header\n0.5 1.0 0.25 0 255 1\n"))
print("OK")
let hit = closestPoint(back, start: .zero, direction: V(0,0,-1), tolerance: 0.01)
precondition(hit == back[0].p)

let draft = try Draft(radius: 1, location: nil)
let draftID = draft.project.id
try draft.append(back)
try draft.checkpoint()
let saved = try draft.finish(points: back, bounds: cloud.extent, location: nil,
    heading: nil, accuracy: nil, height: nil, pressure: nil)
defer { try? FileManager.default.removeItem(at: saved.folder) }
let savedPoints = try saved.load()
precondition(saved.id == draftID && savedPoints.count == back.count && savedPoints[1].rgb == back[1].rgb)
let empty = try Draft(radius: nil, location: nil)
try empty.discard()
precondition(!FileManager.default.fileExists(atPath: empty.project.folder.path))

precondition(MemoryLayout<ProjectedPoint>.stride == 16)
let parallel = Cloud(voxel:0.005)
let testRows = (0..<48_000).map { i in
    ProjectedPoint(x:Float(i%200)*0.01,y:Float(i/200)*0.01,z:-0.8,rgb:0x01332211)
}
let bad: [ProjectedPoint] = [.missing, .init(x:.nan,y:0,z:0,rgb:1), .init(x:0,y:.infinity,z:0,rgb:1)]
bad.withUnsafeBufferPointer(parallel.merge)
precondition(parallel.points.isEmpty)
testRows.withUnsafeBufferPointer(parallel.merge)
testRows.withUnsafeBufferPointer(parallel.merge)
precondition(parallel.points.count == 48_000 && parallel.points[0].rgb == SIMD3<UInt8>(17,34,51))
precondition(parallel.extent.low == V(0,0,-0.8))
let packed = Project.encode(parallel.points)
precondition(packed.count == 48_000*15 && packed[12] == 17 && packed[13] == 34 && packed[14] == 51)
let limited = Cloud()
limited.radius = 0.5
limited.target = V(0,0,-0.8)
testRows.withUnsafeBufferPointer(limited.merge)
precondition(!limited.points.isEmpty && limited.points.allSatisfy {
    let v = $0.p - V(0,0,-0.8)
    return (v*v).sum() <= 0.25
})
print("Parallel projection merge and packed point records OK")

func testAdaptiveRoom() throws {
    let source = Cloud(voxel:0.005)
    for i in 0..<680_000 {
        let v = V(Float(i%850)*0.005+0.001,Float(i/850)*0.005+0.001,-1)
        source.insert(v,color:SIMD3<UInt8>(17,34,UInt8(i&255)))
    }
    precondition(source.needsSpace(for:49_152) && source.points.count==680_000)
    let sample=source.displaySample()
    precondition(sample.count<=24576 && sample.count>=12288 && sample.last?.p==source.points.last?.p)
    precondition(sample.map(\.p)==source.displaySample().map(\.p))
    precondition(source.displaySample(limit:13).count<=13)
    precondition(Cloud().displaySample().isEmpty)
    var offsets=Set<Int>()
    for p in sample {
        let i=Int(p.p.x/0.005)+850*Int(p.p.y/0.005)
        precondition(source.points[i].p==p.p && source.points[i].rgb==p.rgb)
        offsets.insert(i%32)
    }
    precondition(offsets.count==32)
    print("Display sample",sample.count,"points from",source.points.count,"measured colors, stable sample")
    let room = try Draft(radius:nil,location:nil,voxel:source.voxel)
    let id = room.project.id
    defer { try? FileManager.default.removeItem(at:room.project.folder) }
    try room.append(source.points)
    let start = Date()
    let light = source.coarsened()
    print("Room compaction",source.points.count,light.points.count,Int(-start.timeIntervalSinceNow*1000),"ms")
    precondition(light.points.count==170_000 && light.voxel==0.01 && !light.needsSpace(for:49_152))
    precondition(light.points[0].p==source.points[0].p && light.points[1].rgb==source.points[2].rgb)
    try room.replace(with:light)
    let marker = V(-0.4,0.2,-4)
    light.insert(marker,color:SIMD3<UInt8>(47,255,0))
    try room.append([light.points.last!])
    let output = try room.finish(points:light.points,bounds:light.extent,location:nil,heading:nil,accuracy:nil,
                                 height:nil,pressure:nil,actualVoxel:light.voxel)
    let result = try output.load()
    precondition(output.id==id && result.count==170_001 && result.last?.p==marker &&
                 output.voxelSize==0.01 && output.requestedVoxel==0.005)
    precondition(result.map(\.p)==light.points.map(\.p) && result.map(\.rgb)==light.points.map(\.rgb))
    let copy = try Draft(radius:nil,location:nil,voxel:0.005)
    defer { try? FileManager.default.removeItem(at:copy.project.folder) }
    try copy.append([Point(p:V(9,9,9),rgb:SIMD3(1,2,3))])
    let small = Cloud(voxel:0.02)
    small.insert(marker,color:SIMD3<UInt8>(4,5,6))
    try copy.replace(with:small)
    try Draft.recover()
    let projects = try Project.list()
    let restored = projects.first { $0.id==copy.project.id }!
    let read = try restored.load()
    precondition(restored.requestedVoxel==0.005 && restored.voxelSize==0.02 && read[0].p==marker)
    print("Adaptive room depth, color, origin, checkpoint, append and recovery OK")
}
try testAdaptiveRoom()
