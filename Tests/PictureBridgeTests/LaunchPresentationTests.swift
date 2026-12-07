import XCTest
import AppKit
import Carbon
import BridgeCore
@testable import PictureBridge

final class LaunchPresentationTests: XCTestCase {
    private func launchEvent(reason: AEKeyword?) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEOpenApplication,
            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if let reason { event.setParam(NSAppleEventDescriptor(enumCode: reason), forKeyword: keyAEPropData) }
        return event
    }
    func testLoginUsesPersistedPreferenceFromApplesLaunchEvent() {
        var settings = Settings()
        let event = launchEvent(reason: keyAELaunchedAsLogInItem)
        XCTAssertFalse(LaunchPresentation.shouldShowWindow(settings: settings, event: event, arguments: []))
        settings.showWindowAtLogin = true
        XCTAssertTrue(LaunchPresentation.shouldShowWindow(settings: settings, event: event, arguments: []))
    }
    func testManualLaunchOpensSettingsWithBothDisplayOptionsOff() {
        var settings = Settings(); settings.showWindowAtLogin = false; settings.showMenuBarIcon = false
        XCTAssertTrue(LaunchPresentation.shouldShowWindow(settings: settings, event: launchEvent(reason: nil), arguments: []))
        XCTAssertTrue(LaunchPresentation.shouldShowWindow(settings: settings, event: nil, arguments: []))
    }
    func testBackgroundAndServiceLaunchesDoNotPresentWindows() {
        var settings = Settings(); settings.showWindowAtLogin = true
        XCTAssertFalse(LaunchPresentation.shouldShowWindow(settings: settings, event: launchEvent(reason: keyAELaunchedAsServiceItem), arguments: []))
        XCTAssertFalse(LaunchPresentation.shouldShowWindow(settings: settings, event: launchEvent(reason: keyAELaunchedAsLogInItem), arguments: ["--background"]))
    }
}
