import Foundation

func testSurvey(_ dir: URL) throws {
    var survey = Survey()
    for p in [V(1,1,-1),V(4,1,-1),V(4,4,-5),V(1,4,-5)] { precondition(survey.add(p)) }
    precondition(!survey.add(V(1,4,-5)))
    precondition(survey.close(tolerance:0.01))
    let derived = survey.face!
    precondition(abs(derived.area-15)<1e-6 && abs(derived.horizontal-12)<1e-6 && derived.peak<1e-8)
    precondition(abs(survey.total-16)<1e-6 && abs(survey.angle(at:2)!-90)<1e-6)
    precondition(abs(survey.edges[1].slope-36.86989765)<1e-5)
    let roof = MeasureRecord(name:"Dach",marks:survey.marks,closed:true)
    let line = MeasureRecord(name:"  =1+1,\"xyz\"",marks:[V(0,0,0),V(0,-3,0)],closed:false)
    precondition(roof.valid && line.valid && !MeasureRecord(name:"Ungültig",marks:[V.zero],closed:true).valid)
    precondition(Survey(line).edges[0].slope == -90)
    try Survey.csv([roof,line]).write(to:dir.appendingPathComponent("survey.csv"))
    try Survey.dxf([roof,line]).write(to:dir.appendingPathComponent("survey.dxf"))
    let scaled = Survey(roof.rescaled(1.5))
    precondition(abs((scaled.face?.area ?? 0)-33.75)<1e-6)
    survey.undo()
    precondition(!survey.closed)
    survey.marks.swapAt(1,2)
    precondition(!survey.close(tolerance:0.01))
    survey.marks = [V(0,0,0),V(3,0,0),V(3,0.5,-4),V(0,0,-4)]
    precondition(!survey.close(tolerance:0.02))
    var wall = Survey()
    for v in [V(0,0,0),V(0,0,-2),V(0,3,-2),V(0,3,0)] { precondition(wall.add(v)) }
    precondition(wall.close(tolerance:0.01) && wall.face?.area == 6 && wall.face?.horizontal==0)
    print("3D slope, walls, XY projection, angles, crossing rejection, nonplanar rejection and scaling OK")
}
