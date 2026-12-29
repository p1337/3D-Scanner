import Foundation

func testMesh(_ mesh:RSSurface,room:Project) throws {
    let current=MeshRecipe(fusion:false,steps:[MeshEdit(smooth:1,keep:60)],photos:24)
    let change=MeshSettings(source:.current,step:MeshEdit(smooth:2,keep:80),paint:true,images:8)
    let result=try change.recipe(startingWith:current)
    precondition(result.steps.count==2 && !result.fusion && result.photos==8)
    let fresh=try MeshSettings(source:.depth).recipe(startingWith:current)
    precondition(fresh.fusion && fresh.steps.isEmpty && fresh.photos==0 && fresh.normalDistance==true)
    var copy=room
    copy.meshRecipe=result
    let restored=try JSONDecoder().decode(Project.self,from:JSONEncoder().encode(copy))
    precondition(restored.meshRecipe==result)
    var tooLong=result
    tooLong.steps=Array(repeating:change.step,count:8)
    precondition((try? change.recipe(startingWith:tooLong))==nil)
    precondition(!MeshRecipe(photos:65).valid)
    precondition(!MeshEdit(smooth:9).valid && !MeshEdit(keep:9).valid)
    var values=[Double]()
    let edited=try MeshEditor.process(mesh,step:MeshEdit(smooth:2,keep:48)){values.append($0)}
    defer {freeSurface(edited)}
    precondition(edited.indexCount < mesh.indexCount && Double(edited.indexCount)/Double(mesh.indexCount)>=0.48)
    precondition(values==values.sorted() && values.first==0 && values.last==1)
    print("C++ edit called from Swift · \(mesh.indexCount/3) → \(edited.indexCount/3) triangles · \(values.count) progress callbacks · edits restored from JSON")
}
