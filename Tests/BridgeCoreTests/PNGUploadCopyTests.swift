import XCTest
import ImageIO
@testable import BridgeCore

extension BridgeCoreTests {
    func testPNGUploadCopyPreservesAllOriginalChunksPixelsAndSource() throws {
        let source = try image(), before = try Data(contentsOf: source)
        let journal = try store(), folder = WatchedFolder(path: root.path)
        try enqueue(source, journal: journal, folder: folder)
        let record = try XCTUnwrap(journal.records().first)
        let staged = try FileProcessor.stage(record, in: root.appendingPathComponent("stage"))
        XCTAssertTrue(try PNGUploadCopy.prepare(staged, albumID: "mac-one"))
        let after = try Data(contentsOf: staged.url)
        XCTAssertNotEqual(before, after)
        XCTAssertEqual(try Data(contentsOf: source), before)
        // Inserting before IEND leaves every original byte in its original order.
        XCTAssertEqual(after.prefix(before.count - 12), before.dropLast(12))
        XCTAssertEqual(after.suffix(12), before.suffix(12))
        func bitmap(_ bytes: Data) throws -> CGImage {
            let image = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
            XCTAssertEqual(CGImageSourceGetStatus(image), .statusComplete)
            return try XCTUnwrap(CGImageSourceCreateImageAtIndex(image, 0, nil))
        }
        let a = try bitmap(before), b = try bitmap(after)
        XCTAssertEqual(a.width, b.width); XCTAssertEqual(a.height, b.height)
        XCTAssertEqual(a.bitsPerComponent, b.bitsPerComponent)
        XCTAssertEqual(a.alphaInfo, b.alphaInfo)
        XCTAssertEqual(a.dataProvider?.data as Data?, b.dataProvider?.data as Data?)
    }
    func testPNGIdentityIsStableAcrossRetryAndDistinctAcrossFilesAndMacs() throws {
        let source = try image(), duplicate = try image("duplicate.png")
        let journal = try store(), folder = WatchedFolder(path: root.path)
        try enqueue(source, journal: journal, folder: folder)
        try enqueue(duplicate, journal: journal, folder: folder)
        let records = try journal.records()
        XCTAssertEqual(records.count, 2)
        let first = PNGUploadCopy.resourceID(record: records[0], albumID: "mac-one")
        XCTAssertEqual(first, PNGUploadCopy.resourceID(record: records[0], albumID: "mac-one"))
        XCTAssertNotEqual(first, PNGUploadCopy.resourceID(record: records[1], albumID: "mac-one"))
        XCTAssertNotEqual(first, PNGUploadCopy.resourceID(record: records[0], albumID: "mac-two"))
        let staged = try FileProcessor.stage(records[0], in: root.appendingPathComponent("stage"))
        try PNGUploadCopy.prepare(staged, albumID: "mac-one")
        let once = try Data(contentsOf: staged.url)
        try PNGUploadCopy.prepare(staged, albumID: "mac-one")
        XCTAssertEqual(once, try Data(contentsOf: staged.url))
        let retry = try FileProcessor.stage(records[0], in: root.appendingPathComponent("stage"))
        try PNGUploadCopy.prepare(retry, albumID: "mac-one")
        XCTAssertEqual(once, try Data(contentsOf: retry.url))
    }
    func testPNGUploadCopyRejectsSourceAndInvalidChunksBeforeChangingFiles() throws {
        let source = try image(), before = try Data(contentsOf: source)
        let journal = try store(), folder = WatchedFolder(path: root.path)
        try enqueue(source, journal: journal, folder: folder)
        let record = try XCTUnwrap(journal.records().first)
        XCTAssertThrowsError(try PNGUploadCopy.prepare(PreparedImage(record: record, url: source), albumID: "mac"))
        XCTAssertEqual(before, try Data(contentsOf: source))
        let staged = try FileProcessor.stage(record, in: root.appendingPathComponent("stage"))
        var corrupt = before; corrupt[29] ^= 1 // IHDR checksum
        try corrupt.write(to: staged.url)
        XCTAssertThrowsError(try PNGUploadCopy.prepare(staged, albumID: "mac"))
        XCTAssertEqual(try Data(contentsOf: staged.url), corrupt)
        XCTAssertThrowsError(try PNGUploadCopy.addingIdentity(to: before.dropLast(), id: "one"))
        var badLength = before; badLength[8] = 127
        XCTAssertThrowsError(try PNGUploadCopy.addingIdentity(to: badLength, id: "one"))
        XCTAssertThrowsError(try PNGUploadCopy.addingIdentity(to: before, id: "invalid\0text"))
        XCTAssertEqual(before, try Data(contentsOf: source))
    }
    func testNonPNGBytesRemainUnchangedAndExistingPNGTextIsPreserved() throws {
        let jpegBytes = Data([255, 216, 255, 224, 0, 16, 74, 70, 73, 70])
        XCTAssertEqual(try PNGUploadCopy.addingIdentity(to: jpegBytes, id: "new"), jpegBytes)
        let source = try image(), before = try Data(contentsOf: source)
        let old = try PNGUploadCopy.addingIdentity(to: before, id: "older-resource-id")
        let new = try PNGUploadCopy.addingIdentity(to: old, id: "new-resource-id")
        XCTAssertEqual(new.prefix(old.count - 12), old.dropLast(12))
        XCTAssertEqual(new.suffix(12), old.suffix(12))
        XCTAssertEqual(try PNGUploadCopy.addingIdentity(to: new, id: "new-resource-id"), new)
    }
}
