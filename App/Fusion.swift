import Foundation

enum FusionIssue: LocalizedError {
    case setup, overlap
    var errorDescription: String? {
        switch self {
        case .setup: return "Der Ausschnitt ist zu groß für die Tiefenfusion. Verkleinere ihn oder verwende die schnelle Oberfläche."
        case .overlap: return "Zu wenig überlappende Tiefenbilder. Verwende die schnelle Oberfläche oder scanne langsamer aus mehreren Blickrichtungen."
        }
    }
}

enum DepthFusion {
    static let maxViews = 160

    /// A successful call transfers the mesh to the caller. The voxel volume is
    /// released on all exit paths, including explicit cancellation.
    static func build(_ points: [Point], project: Project, progress: (Double) -> Void) throws
        -> (mesh: RSSurface, bounds: Bounds, views: Int) {
        try Task.checkCancellation()
        guard points.count >= 3, points.count <= Cloud.limit else { throw FusionIssue.setup }
        let frames = try project.selectedFrames(limit:maxViews)
        guard frames.count >= 2 else { throw FusionIssue.overlap }
        var xyz = [Float]()
        xyz.reserveCapacity(points.count*3)
        var bounds = Bounds()
        for value in points {
            xyz.append(value.p.x)
            xyz.append(value.p.y)
            xyz.append(value.p.z)
            bounds.add(value.p)
        }
        let spacing = project.voxelSize ?? 0.01
        let scale = project.scaleFromSensor ?? 1
        guard let volume = rsBeginFusion(xyz,Int32(points.count),spacing) else { throw FusionIssue.setup }
        defer { rsFreeFusion(volume) }
        var used = 0
        progress(0.06)
        for (i,item) in frames.enumerated() {
            try Task.checkCancellation()
            let h = try item.header()
            let raw = try project.fittingPixels(item,h)
            let k = [h.intrinsics.x,h.intrinsics.y,h.intrinsics.z,h.intrinsics.w]
            let updated = raw.withUnsafeBytes { bytes in
                rsIntegrate(volume,bytes.bindMemory(to:UInt8.self).baseAddress,Int32(bytes.count),
                            Int32(h.width),Int32(h.height),k,h.cameraToScan,h.metricScale(scale),1)
            }
            guard updated>=0 else { throw RecordIssue.corrupt }
            if updated>0 { used += 1 }
            progress(0.06+0.88*Double(i+1)/Double(frames.count))
        }
        try Task.checkCancellation()
        guard used>=2 else { throw FusionIssue.overlap }
        let mesh = rsExtractFusion(volume,2)
        guard mesh.owner != nil && mesh.indexCount>0 else {
            freeSurface(mesh)
            throw FusionIssue.overlap
        }
        progress(1)
        return (mesh,bounds,used)
    }
}
