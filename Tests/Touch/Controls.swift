import XCTest

/// Exercise the real SwiftUI hit targets using the synthetic depth fixture.
final class CaptureTouchTests:XCTestCase {
    @MainActor
    func testCompactControls() throws {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["--rs-test-advanced","-AppleLanguages","(de)","-AppleLocale","de_DE"]
        app.launch()
        let range=app.buttons["scan.adjust.range"]
        let pitch=app.buttons["scan.adjust.pitch"]
        let mask=app.buttons["scan.adjust.mask"]
        let quality=app.buttons["scan.adjust.confidence"]
        let slider=app.sliders.firstMatch
        XCTAssertTrue(range.waitForExistence(timeout:90))
        for button in [quality,range,mask,pitch] {
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.height,43.9)
        }
        XCTAssertFalse(slider.exists)
        XCTAssertFalse(app.staticTexts["RaumScan"].exists)
        XCTAssertFalse(app.staticTexts["Start Scan"].exists)
        XCTAssertFalse(app.segmentedControls["scan.sensor"].exists)
        let outside=app.coordinate(withNormalizedOffset:CGVector(dx:0.14,dy:0.40))
        range.tap()
        XCTAssertTrue(slider.waitForExistence(timeout:15))
        XCTAssertEqual(slider.label,"Maximale Entfernung")
        slider.adjust(toNormalizedSliderPosition:0.42)
        XCTAssertTrue(slider.exists)
        let stored=try XCTUnwrap(range.value as? String)
        outside.tap()
        XCTAssertTrue(slider.waitForNonExistence(timeout:12))
        range.tap()
        XCTAssertTrue(slider.waitForExistence(timeout:15))
        XCTAssertEqual(range.value as? String,stored)
        pitch.tap()
        XCTAssertEqual(slider.label,"Punktabstand")
        pitch.tap()
        XCTAssertTrue(slider.waitForNonExistence(timeout:12))
        mask.tap()
        XCTAssertTrue(app.buttons["Person"].waitForExistence(timeout:12))
        XCTAssertFalse(slider.exists)
        outside.tap()
        XCTAssertTrue(app.buttons["Person"].waitForNonExistence(timeout:12))
        quality.tap()
        XCTAssertTrue(app.buttons["Nur hoch"].waitForExistence(timeout:12))
        app.buttons["Optionen"].tap()
        let modes=app.segmentedControls["scan.sensor"]
        XCTAssertTrue(modes.waitForExistence(timeout:20))
        XCTAssertTrue(modes.buttons["Automatisch"].isSelected)
        modes.buttons["LiDAR S/W"].tap()
        XCTAssertTrue(modes.waitForNonExistence(timeout:20))
        let direct=app.buttons.matching(NSPredicate(format:"label == 'Glättung'")).firstMatch
        XCTAssertTrue(direct.waitForExistence(timeout:30))
        XCTAssertFalse(slider.exists)
        app.buttons["Optionen"].tap()
        XCTAssertTrue(modes.waitForExistence(timeout:20))
        XCTAssertTrue(modes.buttons["LiDAR S/W"].isSelected)
        modes.buttons["Automatisch"].tap()
        XCTAssertTrue(modes.waitForNonExistence(timeout:20))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label == 'Qualität'")).firstMatch.waitForExistence(timeout:30))
        XCTAssertFalse(slider.exists)
        app.terminate()
    }

    @MainActor
    func testDriveHandoffWithoutFolder() throws {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["--rs-test-projects","-AppleLanguages","(de)","-AppleLocale","de_DE"]
        app.launch()
        func find(_ name:String,_ timeout:TimeInterval=24) -> XCUIElement {
            let item=app.descendants(matching:.any).matching(identifier:name).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:timeout),"Missing "+name)
            return item
        }
        let drive=find("projects.drive",90)
        XCTAssertTrue(drive.isHittable)
        drive.tap()
        let row=find("drive.scan")
        XCTAssertTrue(row.isHittable)
        row.tap()
        XCTAssertTrue(find("drive.share").isHittable)
        XCTAssertTrue(find("drive.projectName").exists)
        find("drive.done").tap()
        find("projects.closeDrive").tap()
        find("projects.backups").tap()
        find("backups.drive").tap()
        XCTAssertTrue(find("drive.import").isHittable)
        XCTAssertTrue(find("drive.chooseFolder").isHittable)
        find("drive.pickProject").tap()
        find("drive.scan").tap()
        XCTAssertTrue(find("drive.share").isHittable)
        // No share extension is launched, no account or folder is required.
    }

    @MainActor
    func testPreparePrintInsideEditor() throws {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["--rs-test-firstModel","-AppleLanguages","(de)","-AppleLocale","de_DE"]
        app.launch()
        func find(_ name:String,_ timeout:TimeInterval=24) -> XCUIElement {
            let item=app.descendants(matching:.any).matching(identifier:name).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:timeout),"Missing "+name)
            return item
        }
        // The toolbar replaces the progress strip after the first mesh.
        // Wait for that handoff, then tap the real, stationary gear.
        _=find("model.history",150)
        let gear=app.buttons["model.quality"].firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout:30))
        XCTAssertGreaterThanOrEqual(gear.frame.width,44)
        XCTAssertGreaterThanOrEqual(gear.frame.height,44)
        gear.tap()
        let closed=app.buttons["print.closed"].firstMatch
        let base=app.buttons["print.stand"].firstMatch
        XCTAssertTrue(base.waitForExistence(timeout:24))
        func capture(_ name:String) {
            let item=XCTAttachment(screenshot:app.screenshot())
            item.name=name
            item.lifetime = .keepAlways
            add(item)
        }
        func expectChoice(_ control:XCUIElement,_ on:Bool) {
            let expect=NSPredicate(format:"value == %@",on ? "Ein":"Aus")
            let change=XCTNSPredicateExpectation(predicate:expect,object:control)
            let result=XCTWaiter.wait(for:[change],timeout:15)
            if result != .completed {
                capture("Choice failure")
                print(control.debugDescription)
            }
            XCTAssertEqual(result,.completed,control.identifier+" did not toggle")
        }
        func tapStand(_ turnOn:Bool,at x:CGFloat) {
            XCTAssertTrue(base.isHittable)
            XCTAssertGreaterThanOrEqual(base.frame.height,44)
            base.coordinate(withNormalizedOffset:CGVector(dx:x,dy:0.5)).tap()
            expectChoice(base,turnOn)
            expectChoice(closed,true)
        }
        expectChoice(closed,false)
        expectChoice(base,false)
        tapStand(true,at:0.18)
        // Orbit spans 363.7 mm. The first sheet must use the 180 mm
        // proposal for this crop, not the 5 mm minimum for an empty one.
        let height=find("print.height")
        capture("Round stand and closed volume")
        XCTAssertEqual(height.value as? String,"180")
        tapStand(false,at:0.92)
        tapStand(true,at:0.5)
        XCTAssertEqual(height.value as? String,"180")
        find("print.customize").tap()
        let factor=find("stand.factor",150)
        let thickness=find("stand.thickness")
        let initialFactor=factor.value as? String
        let initialThickness=thickness.value as? String
        // A spoken value such as "1,5 ×" has no percentage. On iOS 26
        // adjust(toNormalizedSliderPosition:) can move just one tick in
        // that case. Drag the actual Orbit thumbs as a user would.
        func drag(_ element:XCUIElement,from start:CGFloat,to end:CGFloat) {
            let at=element.coordinate(withNormalizedOffset:CGVector(dx:start,dy:0.5))
            let dest=element.coordinate(withNormalizedOffset:CGVector(dx:end,dy:0.5))
            at.press(forDuration:0.22,thenDragTo:dest)
        }
        let start=CGFloat(0.37) // Orbit HD, 1.5× between its contact limit and 2.5×.
        capture("Stand default")
        drag(factor,from:start,to:0.09)
        drag(thickness,from:0.17,to:0.29)
        XCTAssertNotEqual(factor.value as? String,initialFactor)
        XCTAssertNotEqual(thickness.value as? String,initialThickness)
        capture("Stand compact")
        // The surrounding SwiftUI summary propagates its identifier to
        // the button. Verify that its own accessible label is usable.
        let reset=app.buttons["Standardwerte"].firstMatch
        XCTAssertTrue(reset.waitForExistence(timeout:15))
        reset.tap()
        XCTAssertEqual(factor.value as? String,initialFactor)
        XCTAssertEqual(thickness.value as? String,initialThickness)
        drag(factor,from:start,to:0.75)
        drag(thickness,from:0.17,to:0.45)
        XCTAssertNotEqual(factor.value as? String,initialFactor)
        XCTAssertNotEqual(thickness.value as? String,initialThickness)
        let targetThickness=thickness.value as? String
        capture("Stand large")
        find("stand.apply").tap()
        XCTAssertTrue(thickness.waitForNonExistence(timeout:25))
        find("calculation.run").tap()
        XCTAssertTrue(find("print.3mf",150).isHittable)
        XCTAssertTrue(find("print.stl").isHittable)
        XCTAssertTrue(find("print.options").isHittable)
        find("print.adjust").tap()
        XCTAssertEqual(find("stand.thickness",60).value as? String,targetThickness)
        find("stand.cancel").tap()
        XCTAssertTrue(thickness.waitForNonExistence(timeout:25))
        find("print.solid").tap()
        let value=find("section.measurement")
        let double=NSPredicate(format:"label BEGINSWITH %@", "2 Konturen")
        let single=NSPredicate(format:"label BEGINSWITH %@", "1 Kontur")
        func checkCount(_ predicate:NSPredicate) {
            let wait=XCTNSPredicateExpectation(predicate:predicate,object:value)
            XCTAssertEqual(XCTWaiter.wait(for:[wait],timeout:25),.completed)
        }
        checkCount(double)
        capture("Contact section")
        find("section.base").tap()
        checkCount(single)
        capture("Round base section")
        find("section.contact").tap()
        checkCount(double)
        find("section.done").tap()
        XCTAssertTrue(value.waitForNonExistence(timeout:20))
        capture("Print with pedestal")
        find("print.done").tap()
        XCTAssertTrue(find("model.quality").isHittable)
        find("model.history").tap()
        let previous=find("history.print")
        capture("Print history")
        previous.tap()
        XCTAssertTrue(find("print.3mf",150).isHittable)
        XCTAssertTrue(find("print.stl").isHittable)
        app.terminate()
    }
}
