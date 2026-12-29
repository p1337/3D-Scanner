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
let saved = try draft.finish(points: back, bounds: cloud.extent, location: nil,
    heading: nil, accuracy: nil, height: nil, pressure: nil)
defer { try? FileManager.default.removeItem(at: saved.folder) }
let savedPoints = try saved.load()
precondition(saved.id == draftID && savedPoints.count == back.count && savedPoints[1].rgb == back[1].rgb)
let empty = try Draft(radius: nil, location: nil)
try empty.discard()
precondition(!FileManager.default.fileExists(atPath: empty.project.folder.path))
