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
        let closed=app.switches["print.closed"].firstMatch
        let base=app.switches["print.stand"].firstMatch
        XCTAssertTrue(base.waitForExistence(timeout:24))
        func capture(_ name:String) {
            let item=XCTAttachment(screenshot:app.screenshot())
            item.name=name
            item.lifetime = .keepAlways
            add(item)
        }
        func expectSwitch(_ control:XCUIElement,_ on:Bool) {
            let expect=NSPredicate(format:"value == %@",on ? "1":"0")
            let change=XCTNSPredicateExpectation(predicate:expect,object:control)
            let result=XCTWaiter.wait(for:[change],timeout:15)
            if result != .completed {
                capture("Switch failure")
                print(control.debugDescription)
            }
            XCTAssertEqual(result,.completed,control.identifier+" did not toggle")
        }
        func tapStand(_ turnOn:Bool) {
            // SwiftUI can expose the entire Form row as a switch. Touch
            // the trailing UISwitch, not the gap between text and thumb.
            let fraction:CGFloat=base.frame.width>100 ? 0.88:0.5
            base.coordinate(withNormalizedOffset:CGVector(dx:fraction,dy:0.5)).tap()
            expectSwitch(base,turnOn)
            expectSwitch(closed,true)
        }
        expectSwitch(closed,false)
        expectSwitch(base,false)
        tapStand(true)
        _=find("print.height")
        capture("Round stand and closed volume")
        tapStand(false)
        tapStand(true)
        find("calculation.run").tap()
        XCTAssertTrue(find("print.3mf",150).isHittable)
        XCTAssertTrue(find("print.stl").isHittable)
        XCTAssertTrue(find("print.options").isHittable)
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
