import Foundation
import SceneKit
import UIKit

enum ModelError: LocalizedError {
    case noSurface, usdz, movie, interrupted, modelFile
    var errorDescription: String? {
        switch self {
        case .noSurface: return "Für eine Oberfläche sind mehr benachbarte Messpunkte erforderlich."
        case .usdz: return "USDZ konnte nicht gespeichert werden. Prüfe den freien Speicher."
        case .modelFile: return "3D-Datei konnte nicht gespeichert werden. Prüfe den freien Speicher."
        case .movie: return "Videoexport nicht möglich. Prüfe den freien Speicher."
        case .interrupted: return "Export unterbrochen. Bitte App während des Exports geöffnet lassen."
        }
    }
}

/// A retained immutable surface can back the viewer, the USDZ and the turntable.
final class ScanModel {
    let mesh: RSSurface
    private(set) var photoCount = 0
    private(set) var photoCoverage = 0
    let extent: Bounds
    let fusedViews: Int
    var triangles: Int { Int(mesh.indexCount)/3 }
    var pitch: Float { mesh.pitch }

    init(_ points: [Point], voxel: Float, quality:ModelQuality = .standard) throws {
        guard points.count > 2 else { throw ModelError.noSurface }
        var xyz = [Float](), rgb = [UInt8]()
        xyz.reserveCapacity(points.count * 3)
        rgb.reserveCapacity(points.count * 3)
        var bounds = Bounds()
        for point in points {
            xyz.append(point.p.x); xyz.append(point.p.y); xyz.append(point.p.z)
            rgb.append(point.rgb.x); rgb.append(point.rgb.y); rgb.append(point.rgb.z)
            bounds.add(point.p)
        }
        let result = buildFineSurface(xyz, rgb, Int32(points.count), voxel,Int32(quality.rawValue))
        guard result.owner != nil && result.indexCount > 0 else { throw ModelError.noSurface }
        mesh = result
        extent = bounds
        fusedViews = 0
    }

    init(fusing points: [Point], project: Project, quality:ModelQuality = .standard, adjustedSpacing:Float?=nil, normalDistance:Bool=false, liveSupport:Bool=false, progress: (Double) -> Void) throws {
        let surface = try DepthFusion.build(points,project:project,quality:quality,adjustedSpacing:adjustedSpacing,normalDistance:normalDistance,liveSupport:liveSupport,progress:progress)
        mesh = surface.mesh
        extent = surface.bounds
        fusedViews = surface.views
    }

    init(editing model: ScanModel, step: MeshEdit, progress: @escaping (Double) -> Void) throws {
        let surface = try MeshEditor.process(model.mesh,step:step,progress:progress)
        mesh = surface
        extent = model.extent
        fusedViews = model.fusedViews
    }

    init(painting model: ScanModel, project: Project, limit:Int=64, progress: (Double) -> Void) throws {
        let bake = try PhotoBake.build(source:model.mesh,project:project,limit:limit,progress:progress)
        mesh = bake.mesh
        extent = model.extent
        fusedViews = model.fusedViews
        photoCount = bake.used
        photoCoverage = 100*bake.covered/max(1,Int(bake.mesh.indexCount)/3)
    }

    private init(cached: RSCachedSurface,bounds: Bounds) {
        mesh = cached.mesh
        extent = bounds
        fusedViews = Int(cached.fusedViews)
        photoCount = Int(cached.photos)
        photoCoverage = Int(cached.coverage)
    }

    /// Use measured point bounds for framing, just like the original mesh.
    static func restore(_ project: Project,points: [Point]) -> ScanModel? {
        guard let saved = ModelCache.shared.fetch(project) else { return nil }
        var bounds = Bounds()
        for value in points where project.crop.contains(value.p) { bounds.add(value.p) }
        guard bounds.low.x.isFinite else { freeSurface(saved.mesh);return nil }
        return ScanModel(cached:saved,bounds:bounds)
    }

    @discardableResult
    func remember(_ project: Project) -> Bool {
        let data = RSCachedSurface(mesh:mesh,fusedViews:Int32(fusedViews),
                                   photos:Int32(photoCount),coverage:Int32(photoCoverage))
        let saved = ModelCache.shared.put(data,project:project)
        if !saved && !Task.isCancelled { ModelCache.shared.remove(project.id) }
        return saved
    }

    deinit { freeSurface(mesh) }

    func sceneGeometry() -> SCNGeometry {
        if photoCount>0, let textured = PhotoBake.geometry(mesh) { return textured }
        return Self.geometry(mesh,linearize:true)
    }

    static func geometry(_ mesh: RSSurface,linearize: Bool = false) -> SCNGeometry {
        let n = Int(mesh.vertexCount)
        let stride = MemoryLayout<RSVertex>.stride
        var data = Data(bytes: mesh.vertices!, count: n*stride)
        if linearize {
            data.withUnsafeMutableBytes { raw in
                let pixels = raw.bindMemory(to:Float.self)
                for i in 0..<n {
                    for c in 6...8 {
                        let j = 10*i+c
                        let value = Int((pixels[j]*255).rounded())
                        pixels[j] = displayRGB[min(max(value,0),255)]
                    }
                }
            }
        }
        func source(_ semantic: SCNGeometrySource.Semantic, _ offset: Int, _ channels: Int) -> SCNGeometrySource {
            SCNGeometrySource(data: data, semantic: semantic, vectorCount: n, usesFloatComponents: true,
                              componentsPerVector: channels, bytesPerComponent: 4, dataOffset: offset, dataStride: stride)
        }
        let indices = Data(bytes: mesh.indices!, count: Int(mesh.indexCount)*4)
        let element = SCNGeometryElement(data: indices, primitiveType: .triangles, primitiveCount: Int(mesh.indexCount)/3, bytesPerIndex: 4)
        let object = SCNGeometry(sources: [source(.vertex,0,3),source(.normal,12,3),source(.color,24,4)], elements: [element])
        let material = SCNMaterial()
        material.isDoubleSided = true
        material.lightingModel = .lambert
        material.diffuse.contents = UIColor.white
        object.materials = [material]
        return object
    }

    func glb() throws -> URL {
        let url = try exportURL("glb")
        guard saveGLB(mesh,url.path)==1 else { throw ModelError.modelFile }
        return url
    }
    func obj() throws -> URL {
        let url = try exportURL("zip").deletingLastPathComponent().appendingPathComponent("RaumScan-OBJ.zip")
        guard saveOBJ(mesh,url.path)==1 else { throw ModelError.modelFile }
        return url
    }

    func usdz() throws -> URL {
        let url = try exportURL("usdz")
        guard saveUSDZ(mesh,url.path) == 1 else { throw ModelError.usdz }
        return url
    }
}

func exportURL(_ ext: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("RaumScan." + ext)
}

func illuminate(_ scene: SCNScene) {
    let ambient = SCNNode()
    ambient.light = SCNLight()
    ambient.light?.type = .ambient
    ambient.light?.intensity = 630
    scene.rootNode.addChildNode(ambient)
    let sun = SCNNode()
    sun.light = SCNLight()
    sun.light?.type = .directional
    sun.light?.intensity = 670
    sun.eulerAngles = SCNVector3(-0.65, -0.5, 0)
    scene.rootNode.addChildNode(sun)
}
