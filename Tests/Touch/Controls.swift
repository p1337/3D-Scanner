import XCTest

/// Exercise the real SwiftUI hit targets using the synthetic depth fixture.
final class CaptureTouchTests:XCTestCase {
    @MainActor
    func testCompactControls() throws {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["--rs-test-advanced","-directLiDAR","NO","-AppleLanguages","(de)","-AppleLocale","de_DE"]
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
        XCTAssertFalse(app.segmentedControls["scan.sensor"].exists)
        let outside=app.coordinate(withNormalizedOffset:CGVector(dx:0.14,dy:0.40))
        range.tap()
        XCTAssertTrue(slider.waitForExistence(timeout:5))
        XCTAssertEqual(slider.label,"Maximale Entfernung")
        slider.adjust(toNormalizedSliderPosition:0.42)
        XCTAssertTrue(slider.exists)
        let stored=try XCTUnwrap(range.value as? String)
        outside.tap()
        XCTAssertTrue(slider.waitForNonExistence(timeout:4))
        range.tap()
        XCTAssertTrue(slider.waitForExistence(timeout:5))
        XCTAssertEqual(range.value as? String,stored)
        pitch.tap()
        XCTAssertEqual(slider.label,"Punktabstand")
        pitch.tap()
        XCTAssertTrue(slider.waitForNonExistence(timeout:4))
        mask.tap()
        XCTAssertTrue(app.buttons["Person"].waitForExistence(timeout:4))
        XCTAssertFalse(slider.exists)
        outside.tap()
        XCTAssertTrue(app.buttons["Person"].waitForNonExistence(timeout:4))
        quality.tap()
        XCTAssertTrue(app.buttons["Nur hoch"].waitForExistence(timeout:4))
        app.buttons["Optionen"].tap()
        let modes=app.segmentedControls["scan.sensor"]
        XCTAssertTrue(modes.waitForExistence(timeout:8))
        XCTAssertTrue(modes.buttons["Automatisch"].isSelected)
        modes.buttons["LiDAR S/W"].tap()
        XCTAssertTrue(modes.waitForNonExistence(timeout:8))
        let direct=app.buttons.matching(NSPredicate(format:"label == 'Glättung'")).firstMatch
        XCTAssertTrue(direct.waitForExistence(timeout:30))
        XCTAssertFalse(slider.exists)
        app.buttons["Optionen"].tap()
        XCTAssertTrue(modes.waitForExistence(timeout:8))
        XCTAssertTrue(modes.buttons["LiDAR S/W"].isSelected)
        modes.buttons["Automatisch"].tap()
        XCTAssertTrue(modes.waitForNonExistence(timeout:8))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label == 'Qualität'")).firstMatch.waitForExistence(timeout:30))
        XCTAssertFalse(slider.exists)
        app.terminate()
    }
}
