import Foundation

enum SurfaceEditIssue: LocalizedError {
    case limit, noResult
    var errorDescription: String? {
        switch self {
        case .limit: return "Bitte von den Messpunkten oder den Tiefenbildern neu beginnen. Acht Änderungen sind gespeichert."
        case .noResult: return "Das Modell konnte nicht bearbeitet werden. Verwende einen kleineren Ausschnitt."
        }
    }
}

/// The C++ worker reports synchronously on the Swift calling thread, even
/// when it splits the numerical work over several CPU cores.
private final class MeshObserver {
    let report: (Double) -> Void
    init(_ report: @escaping (Double) -> Void) {self.report=report}
}

enum MeshEditor {
    static func process(_ source:RSSurface,step:MeshEdit,progress:@escaping (Double)->Void) throws -> RSSurface {
        try Task.checkCancellation()
        guard step.valid else {throw SurfaceEditIssue.noResult}
        let observer=MeshObserver(progress)
        let result=withExtendedLifetime(observer) {
            rsEditSurface(source,Int32(step.smooth),Int32(step.keep),{ context,fraction in
                guard !Task.isCancelled,let context else {return 0}
                let receiver=Unmanaged<MeshObserver>.fromOpaque(context).takeUnretainedValue()
                receiver.report(Double(fraction))
                return Task.isCancelled ? 0 : 1
            },Unmanaged.passUnretained(observer).toOpaque())
        }
        if Task.isCancelled {
            freeSurface(result)
            throw CancellationError()
        }
        guard result.owner != nil else {throw SurfaceEditIssue.noResult}
        return result
    }
}

enum SurfaceSource:String,CaseIterable {
    case current="Modell", fast="Punkte", depth="Tiefenbilder"
}

struct MeshSettings: Equatable {
    var source:SurfaceSource = .fast
    var step=MeshEdit()
    var paint=false
    var images=32

    func recipe(startingWith current:MeshRecipe?) throws -> MeshRecipe {
        var result:MeshRecipe
        if source == .current {
            guard let current else {throw SurfaceEditIssue.noResult}
            result=current
        } else {
            result=MeshRecipe(fusion:source == .depth,normalDistance:source == .depth ? true:nil)
        }
        result.photos=paint ? images:0
        if step.active {result.steps.append(step)}
        guard result.valid else {throw SurfaceEditIssue.limit}
        return result
    }
}

#if !MESH_CHECK
struct ProcessedMesh {
    let model:ScanModel
    let recipe:MeshRecipe
    let originalCount:Int
    let notice:String?
}

extension MeshRecipe {
    /// If geometry is supplied, continue at the last applied step. Never
    /// overwrite its atlas. There is only one camera bake after all edits.
    func calculate(points:[Point], project:Project, startingWith input:ScanModel?=nil,
                   completed:Int=0, onGeometry:((ScanModel)->Void)?=nil,
                   progress:@escaping (String,Double)->Void) throws -> ProcessedMesh {
        try Task.checkCancellation()
        guard valid, (0...steps.count).contains(completed),completed==0 || input != nil else {
            throw SurfaceEditIssue.noResult
        }
        let remaining=steps.dropFirst(completed)
        let buildWeight:Double = input != nil ? 0 : (fusion ? 3 : 1.2)
        let editWeight:Double = Double(remaining.count)
        let total=max(0.1,buildWeight+editWeight+(photos>0 ? 2:0))
        var model:ScanModel
        if let input {model=input}
        else if fusion {
            progress("Tiefenbilder verbinden",0)
            model=try ScanModel(fusing:points,project:project,quality:quality ?? .standard,adjustedSpacing:adjustedSpacing,
                                normalDistance:normalDistance==true,liveSupport:liveSupport==true) {p in
                progress("Tiefenbilder verbinden",buildWeight*p/total)
            }
        } else {
            progress("Oberfläche aufbauen",0)
            model=try ScanModel(points,voxel:project.voxelSize ?? 0.01,quality:quality ?? .standard)
        }
        let before=model.triangles
        try Task.checkCancellation()
        if remaining.isEmpty && model.photoCount>0 {
            progress("Farben vorbereiten",0)
            model=try ScanModel(editing:model,step:MeshEdit()){_ in}
        }
        for (i,step) in remaining.enumerated() {
            let start=buildWeight+Double(i)
            let label=step.keep<100 ? (step.smooth>0 ? "Glätten und vereinfachen":"Vereinfachen"):"Glätten"
            model=try ScanModel(editing:model,step:step) {p in progress(label,(start+p)/total)}
            try Task.checkCancellation()
        }
        // The intermediate mesh stays immutable. It can already be turned
        // in the viewer while another worker builds a new textured mesh.
        try Task.checkCancellation()
        onGeometry?(model)
        var actual=self
        var hint:String?
        if photos>0 {
            let label="Fototextur"
            do {
                model=try ScanModel(painting:model,project:project,limit:photos) { p in
                    progress(label,(buildWeight+editWeight+2*p)/total)
                }
            } catch let problem as PhotoPaintError {
                // Dark or partially covered scans still have a valid surface.
                actual.photos=0
                hint=problem.localizedDescription
            }
        }
        try Task.checkCancellation()
        progress("Modell fertig",1)
        return ProcessedMesh(model:model,recipe:actual,originalCount:before,notice:hint)
    }
}
#endif
