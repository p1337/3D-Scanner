import Foundation

enum FusionIssue: LocalizedError {
    case setup, overlap, budget(Float)
    var errorDescription: String? {
        switch self {
        case .budget(_):return "Die Oberfläche benötigt ein gröberes Raster."
        case .setup: return "Der Ausschnitt ist zu groß für die Tiefenfusion. Verkleinere ihn oder verwende die schnelle Oberfläche."
        case .overlap: return "Zu wenig überlappende Tiefenbilder. Verwende die schnelle Oberfläche oder scanne langsamer aus mehreren Blickrichtungen."
        }
    }
}

enum DepthFusion {
    static let maxViews = 160

    // A selection, a joined trajectory or a mask can change which samples
    // are eligible. In these cases only the retained RGB-D images count.
    static func canConfirm(_ project:Project,_ points:[Point]) -> Bool {
        project.hasViewData==true && project.radius==nil && project.personMask != true &&
            project.cleanedGeometry != true && (project.excludedFrames ?? []).isEmpty &&
            project.highConfidenceOnly != true && project.filterDepthEdges != true &&
            (project.cameraCuts ?? []).isEmpty && points.contains {$0.grade==3}
    }

    /// A successful call transfers the mesh to the caller. The voxel volume is
    /// released on all exit paths, including explicit cancellation.
    static func build(_ points: [Point], project: Project, quality:ModelQuality = .standard, adjustedSpacing:Float?=nil, normalDistance:Bool=false, liveSupport:Bool=false, progress: (Double) -> Void) throws
        -> (mesh: RSSurface, bounds: Bounds, views: Int) {
        try Task.checkCancellation()
        guard points.count >= 3, points.count <= Cloud.limit else { throw FusionIssue.setup }
        let frames = try project.selectedFrames(limit:quality.depthLimit)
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
        let spacing = adjustedSpacing ?? project.voxelSize ?? 0.01
        let scale = project.scaleFromSensor ?? 1
        let owner = quality == .standard ? rsBeginFusion(xyz,Int32(points.count),spacing)
            : rsBeginFineFusion(xyz,Int32(points.count),spacing,Int32(quality.rawValue))
        guard let volume=owner else { throw FusionIssue.setup }
        defer { rsFreeFusion(volume) }
        if normalDistance,rsUseNormalDistance(volume) != 1 {throw FusionIssue.setup}
        var confirm=normalDistance && liveSupport && canConfirm(project,points)
        var used = 0
        progress(0.06)
        for (i,item) in frames.enumerated() {
            try Task.checkCancellation()
            let h = try item.header()
            if h.masked {confirm=false}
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
        if confirm {
            let views=points.map(\.view)
            let accepted=rsConfirmDepth(volume,xyz,views,Int32(points.count),project.voxelSize ?? spacing,scale)
            guard accepted>=0 else {throw FusionIssue.setup}
            try Task.checkCancellation()
        }
        let mesh = rsExtractFusion(volume,2)
        if Task.isCancelled {
            freeSurface(mesh)
            throw CancellationError()
        }
        guard mesh.owner != nil && mesh.indexCount>0 else {
            freeSurface(mesh)
            let pitch=rsRecommendedPitch(volume)
            if pitch>0 && quality != .standard {
                throw FusionIssue.budget(pitch/(quality == .maximum ? 0.38:0.56))
            }
            throw FusionIssue.overlap
        }
        progress(1)
        return (mesh,bounds,used)
    }
}
