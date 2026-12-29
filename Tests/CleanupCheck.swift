import Foundation

func testCleaning() throws {
    let pts = (0..<200).map { i in
        Point(p:V(Float(i%100)*0.004, Float(i/100), -1),rgb:SIMD3<UInt8>(17,UInt8(i),4))
    }
    let project = Project(name:"Test",extent:Bounds(),crop:Bounds(),count:pts.count)
    var edits = CloudSelection(pts)
    var setup = CleanOptions(voxel:0.005)
    try edits.apply(.keepPart,seed:pts[130].p,options:setup)
    precondition(edits.displayed.map(\.p) == pts.suffix(100).map(\.p))
    setup.radius = 0.05
    try edits.apply(.erase,seed:pts[110].p,options:setup)
    let cut = edits.displayed
    precondition(cut.count>60 && cut.count<95)
    edits.undo()
    precondition(edits.displayed.count==100 && edits.canUndo && edits.canRedo)
    edits.undo()
    precondition(edits.removed==0 && !edits.canUndo)
    edits.redo()
    edits.redo()
    precondition(edits.displayed.map(\.rgb)==cut.map(\.rgb) && !edits.canRedo)
    let copy = try edits.save(project)
    defer { try? FileManager.default.removeItem(at:copy.folder) }
    let result = try copy.load()
    precondition(result.map(\.p)==cut.map(\.p) && copy.cleanedGeometry==true && project.cleanedGeometry==nil)
    precondition(copy.id != project.id && result.allSatisfy { copy.crop.contains($0.p) })
    edits.undo()
    try edits.apply(.erase,seed:pts[188].p,options:setup)
    precondition(!edits.canRedo)
    setup.radius = 5
    do { try edits.apply(.erase,seed:pts[125].p,options:setup); fatalError() }
    catch CleaningProblem.empty {}
    precondition(!edits.displayed.isEmpty)
    print("Non-destructive edit history, branch, persistence and empty-cloud protection OK")
}
