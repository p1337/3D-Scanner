import Foundation

/// A replay is read-only until its entire geometry and any requested atlas
/// have been built. A failed or cancelled replay cannot move the selection.
struct RestoredVersion {
    let project:Project
    let visible:[Point]
    let model:ScanModel?

    static func build(_ version:UUID,in source:Project,points:[Point],
                      progress:@escaping (String,Double)->Void) throws -> Self {
        var document=try source.selecting(version)
        let visible=points.filter {document.crop.contains($0.p)}
        guard !visible.isEmpty else {throw VersionError.invalid}
        try Task.checkCancellation()
        var model:ScanModel?
        if let recipe=document.meshRecipe {
            let result=try recipe.calculate(points:visible,project:document,progress:progress)
            guard result.recipe==recipe,recipe.photos==0 || result.model.photoCount>0 else {throw VersionError.invalid}
            model=result.model
        } else if document.currentVersion?.stage == .preview {
            progress("Vorschau",0.15)
            model=try ScanModel(visible,voxel:document.voxelSize ?? 0.01)
        }
        try Task.checkCancellation()
        if let model {
            document.describeVersion(pitch:model.pitch,faces:model.triangles,
                                     photos:model.photoCount,coverage:model.photoCoverage)
        }
        return RestoredVersion(project:document,visible:visible,model:model)
    }
}

extension Project {
    /// A replay of the original RGB-D samples is a separate point cloud,
    /// never a destructive edit of the currently displayed scan.
    func rebuildOriginals(quality:ModelQuality,progress:(Double)->Void) throws -> Project {
        let factor:Float
        switch quality {case .standard:factor=1;case .fine:factor=0.65;case .maximum:factor=0.40}
        let initial=requestedVoxel ?? voxelSize ?? 0.01
        var settings=RebuildSettings()
        settings.spacing=max(0.005,min(0.05,initial*factor))
        settings.useCrop=true
        settings.align=true
        settings.adaptive=true
        settings.objectMask=useFrameMasks ?? true
        settings.highestConfidence=highConfidenceOnly ?? false
        settings.cleanEdges=filterDepthEdges ?? false
        settings.skip=Set(excludedFrames ?? [])
        return try rebuild(settings,progress:progress)
    }
}
