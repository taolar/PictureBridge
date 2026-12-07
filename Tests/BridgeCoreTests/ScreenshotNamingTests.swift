import Foundation
import XCTest
@testable import BridgeCore

final class ScreenshotNamingTests: XCTestCase {
    func testSystemAndSnipasteCollisionWithExistingSourceAndRescan() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let device = "mbp16-2021"
        var watch = WatchedFolder(path:dir.path);watch.screenshotDevice = device
        let cases = [
            ("截屏2026-11-08 下午1.25.06.png",device+"_system_20261108-132506_2.png",UInt8(42)),
            ("Snipaste_2026-11-08_12-10-09.png",device+"_snipaste_20261108-121009.png",UInt8(10)),
            ("录屏2026-11-08 13.25.06.mov",device+"_screenrecord_20261108-132506.mov",UInt8(33)),
            (device+"_system_20261108-132506.png",device+"_system_20261108-132506.png",UInt8(91))
        ]
        for (name,_,byte) in cases {try Data([byte]).write(to:dir.appendingPathComponent(name))}
        for _ in 0..<2 {
            let scan=FileScanner.scan(folder:watch)
            XCTAssertTrue(scan.errors.isEmpty)
            XCTAssertEqual(Set(scan.candidates.map{URL(fileURLWithPath:$0.path).lastPathComponent}),Set(cases.map{$0.1}))
            for (_,name,byte) in cases {XCTAssertEqual(try Data(contentsOf:dir.appendingPathComponent(name)),Data([byte]))}
        }
    }
}
