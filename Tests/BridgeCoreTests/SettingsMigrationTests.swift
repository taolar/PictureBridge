import XCTest
@testable import BridgeCore

final class SettingsMigrationTests: XCTestCase {
    func testLegacySettingsKeepAlbumFoldersAndLoginWhenDisplayKeysAreMissing() throws {
        let legacy = Data(#"{"nickname":"原来的相簿","albumID":"existing-album","timeZoneID":"Asia/Shanghai","folders":[{"id":"985CB294-C2D3-4965-9CF9-B02C4E69F5D7","path":"/Pictures/Screenshot","bookmark":"AQID","recursive":true,"enabled":true}],"paused":true,"loginWanted":false}"#.utf8)
        let settings = try JSONDecoder().decode(Settings.self, from: legacy)
        XCTAssertEqual(settings.nickname, "原来的相簿")
        XCTAssertEqual(settings.albumID, "existing-album")
        XCTAssertEqual(settings.timeZoneID, "Asia/Shanghai")
        XCTAssertTrue(settings.paused); XCTAssertFalse(settings.loginWanted)
        XCTAssertEqual(settings.folders.count, 1)
        XCTAssertEqual(settings.folders[0].bookmark, Data([1,2,3]))
        XCTAssertTrue(settings.folders[0].recursive); XCTAssertTrue(settings.folders[0].enabled)
        XCTAssertFalse(settings.showWindowAtLogin); XCTAssertTrue(settings.showMenuBarIcon)
    }
    func testDisplayOptionsSurviveSavingAndReloadingSettings() throws {
        var settings = Settings(nickname: "工作 Mac")
        settings.showWindowAtLogin = true; settings.showMenuBarIcon = false
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: data), settings)
    }
}
