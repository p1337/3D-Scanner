import Foundation

func testHistory(_ directory:URL) throws {
    let a=Point(p:V(-1,0,0),rgb:.zero),b=Point(p:V(0,0,0),rgb:.zero),c=Point(p:V(1,1,1),rgb:.zero)
    for pitch:Float in [0.002,0.0035,0.005,0.01,0.05,0.07] {
        let steps=ModelQuality.allCases.map {$0.replaySpacing(pitch)}
        precondition(steps[0]<=pitch && steps[2]>=0.002 && steps[2]<=steps[1] && steps[1]<=steps[0])
        if pitch>=0.0035 {precondition(steps[2]<steps[0])}
    }
    let extent=Bounds(low:a.p,high:c.p)
    var doc=Project(name:"Versions",extent:extent,crop:Bounds(low:b.p,high:c.p),count:3,voxelSize:0.02)
    let fm=FileManager.default
    defer {try? fm.removeItem(at:doc.folder)}
    let bytes=try JSONEncoder().encode(doc)
    precondition(!String(decoding:bytes,as:UTF8.self).contains("versions"))
    doc.prepareVersions(pitch:0.035,faces:55)
    precondition(doc.validVersions && doc.versions?.count==2 && doc.currentVersion?.stage == .preview)
    let legacy=try JSONDecoder().decode(MeshRecipe.self,from:Data(#"{"fusion":true,"steps":[],"photos":18}"#.utf8))
    precondition(legacy.normalDistance==nil && legacy.liveSupport==nil && legacy.valid)
    precondition(!MeshRecipe(fusion:false,normalDistance:true).valid)
    precondition(!MeshRecipe(fusion:true,liveSupport:true).valid)
    precondition(!MeshRecipe(fusion:false,normalDistance:true,liveSupport:true).valid)
    let settings=MeshRecipe(fusion:true,steps:[MeshEdit(smooth:1)],photos:24,quality:.fine,normalDistance:true,liveSupport:true)
    doc.addResult(settings,pitch:0.012,faces:2020,photos:10,coverage:84,before:2020)
    precondition(doc.validVersions && doc.versions?.map(\.stage)==[.points,.preview,.depth,.geometry,.texture])
    precondition(doc.versions?[2].recipe?.normalDistance==true)
    precondition(doc.versions?[2].recipe?.liveSupport==true)
    let output=doc.selectedVersion!,smooth=doc.versions![3].id
    let original=try doc.selecting(doc.versions![0].id)
    precondition(original.crop==extent && original.meshRecipe==nil && original.versions==doc.versions)
    var branch=try doc.selecting(smooth)
    precondition(branch.meshRecipe?.photos==0 && branch.meshRecipe?.quality == .fine)
    branch.addResult(MeshRecipe(steps:[MeshEdit(keep:50)],quality:.maximum),
                     pitch:0.008,faces:3848,photos:0,coverage:0,before:7696,edited:true)
    precondition(branch.validVersions && branch.versions?.count==6)
    precondition(branch.currentVersion?.parent==smooth && branch.selectedVersion != output)
    let latest=branch.selectedVersion!
    let closed=PrintRecord(crop:branch.crop,settings:PrintSettings(height:110),diameter:0,triangles:656084)
    var stand=PrintRecord(crop:extent,settings:PrintSettings(height:110,stand:true,detail:2),
                          diameter:101.735,triangles:726268,palette:[12,10,20,255,255,255])
    let added=try branch.rememberPrint(closed)
    let addedStand=try branch.rememberPrint(stand)
    let same=try branch.rememberPrint(stand)
    precondition(added && addedStand && !same && branch.prints?.count==2 && branch.validVersions)
    precondition(closed.settings.totalHeight==110 && stand.settings.totalHeight==115)
    let legacyData=Data(#"{"height":110,"stand":true,"detail":2,"bridge":1,"colors":4}"#.utf8)
    let legacyPrint=try JSONDecoder().decode(PrintSettings.self,from:legacyData)
    precondition(legacyPrint==stand.settings && legacyPrint.factor==1.5 && legacyPrint.thickness==5)
    var adjusted=stand
    adjusted.id=UUID()
    adjusted.settings.factor=1.15
    adjusted.settings.thickness=8.5
    adjusted.diameter=77.9
    let recorded=try branch.rememberPrint(adjusted)
    precondition(recorded && adjusted.settings.totalHeight==118.5 && branch.prints?.count==3)
    var removed=adjusted.settings
    removed.stand=false
    precondition(removed.totalHeight==110)
    var invalidPrint=branch
    invalidPrint.prints=[stand,stand]
    precondition(!invalidPrint.validVersions)
    for i in 0...11 {
        var item=stand
        switch i {
        case 0:item.settings.height = .infinity
        case 1:item.settings.colors=1
        case 2:item.settings.bridge=3
        case 3:item.diameter=0
        case 4:item.crop.low.x = -4
        case 5:item.palette=[1,2]
        case 6:item.settings.factor=0.4
        case 7:item.settings.factor=2.6
        case 8:item.settings.thickness=0
        case 9:item.settings.thickness=31
        case 10:item.settings.factor = .nan
        default:item.settings.detail=9
        }
        invalidPrint.prints=[item]
        precondition(!invalidPrint.validVersions && (try? branch.rememberPrint(item))==nil)
    }
    stand.settings.stand=false
    precondition(!stand.valid(extent))
    try branch.save([a,b,c])
    let found=try Project.list().first {$0.id==branch.id}!
    let previous=try found.selecting(output)
    precondition(previous.meshRecipe==settings && previous.currentVersion?.coverage==84)
    precondition(previous.versions?.last?.id==latest && previous.versions?.count==6)
    let points=try previous.load()
    let copy=try previous.derived(points:points,bounds:extent,suffix:"copy") {_ in}
    defer {try? fm.removeItem(at:copy.folder)}
    precondition(copy.familyID==doc.id && copy.parentProjectID==doc.id && copy.versions==nil && copy.prints==nil && copy.meshRecipe==nil)
    var exported=previous
    exported.rootProjectID=UUID()
    exported.parentProjectID=UUID()
    let url=directory.appendingPathComponent("versions.raumscan")
    try ProjectBackup.write(exported,to:url)
    try ProjectBackup.readArchive(url,comparing:exported)
    let imported=try ProjectBackup.readArchive(url)
    defer {try? fm.removeItem(at:imported.folder)}
    precondition(imported.versions==exported.versions && imported.selectedVersion==output && imported.familyID==imported.id)
    precondition(imported.prints==branch.prints && imported.prints?.count==3)
    let revisited=try imported.selecting(latest)
    precondition(revisited.meshRecipe?.quality == .maximum)
    for i in 0...6 {
        var bad=exported
        switch i {
        case 0:bad.versions![2].parent=latest
        case 1:bad.versions![2].id=latest
        case 2:bad.versions![1].pitch=Float.infinity
        case 3:bad.versions![2].crop.low.x = -3
        case 4:bad.versions![3].recipe?.steps=[MeshEdit(smooth:18)]
        case 5:bad.selectedVersion=UUID()
        default:bad.versions![4].recipe=nil
        }
        precondition(!bad.validVersions)
        precondition((try? bad.selecting(smooth))==nil)
        let path=directory.appendingPathComponent("bad-\(i).raumscan")
        precondition((try? ProjectBackup.write(bad,to:path))==nil && !fm.fileExists(atPath:path.path))
    }
    print("Reversible raw, preview, depth, refined, textured, printed and alternate edits · close, reopen, backup and lineage OK")
}
