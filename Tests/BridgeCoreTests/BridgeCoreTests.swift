import XCTest
import SQLite3
import ImageIO
import UniformTypeIdentifiers
@testable import BridgeCore

final class BridgeCoreTests:XCTestCase {
    var root:URL!
    override func setUpWithError() throws {
        root=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("PictureBridgeTests-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    }
    override func tearDownWithError() throws {try FileManager.default.removeItem(at:root)}
    func image(_ name:String="system_mbp14_20261106_142652.png",in directory:URL?=nil, red:UInt8=42)throws->URL {
        let url=(directory ?? root!).appendingPathComponent(name)
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        let pixel:[UInt8]=[red,130,140,255]
        let provider=CGDataProvider(data:Data(pixel) as CFData)!
        let bitmap=CGImage(width:1,height:1,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)!
        let dest=CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(dest,bitmap,nil);XCTAssertTrue(CGImageDestinationFinalize(dest))
        try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSinceNow:-10)],ofItemAtPath:url.path)
        return url
    }
    func store()throws->Journal{try Journal(url:root.appendingPathComponent("records.sqlite"))}
    @discardableResult func enqueue(_ url:URL,journal:Journal,folder:WatchedFolder)throws->Int64?{
        let c=try FileScanner.candidate(at:url,folderID:folder.id)
        let result=try FileProcessor.inspect(c,timeZone:TimeZone(identifier:"Asia/Shanghai")!)
        return try journal.enqueue(c,digest:result.0,capture:result.1.date,source:result.1.source)
    }
    func testScreenshotTimeUsesFilenameNotMigrationDate()throws{
        let date=try XCTUnwrap(DateResolver.filenameDate("snipaste_mba13_20261008_125843.png",timeZone:TimeZone(identifier:"Asia/Shanghai")!))
        XCTAssertEqual(ISO8601DateFormatter().string(from:date),"2026-10-08T04:58:43Z")
    }
    func testSystemScreenshotLocalizedAndTwelveHourNames()throws{
        let zone=TimeZone(secondsFromGMT:0)!
        XCTAssertEqual(DateResolver.filenameDate("截屏2026-11-06 14.26.52.png",timeZone:zone),DateResolver.filenameDate("Screenshot 2026-11-06 at 2.26.52 PM.png",timeZone:zone))
        XCTAssertEqual(ISO8601DateFormatter().string(from:try XCTUnwrap(DateResolver.filenameDate("Screenshot 2026-11-06 at 12.00.00 AM.png",timeZone:zone))),"2026-11-06T00:00:00Z")
    }
    func testInvalidCalendarDateIsRejected(){
        XCTAssertNil(DateResolver.filenameDate("system_20260230_120000.png",timeZone:.current))
        XCTAssertNil(DateResolver.filenameDate("system_20261106_250000.png",timeZone:.current))
    }
    func testRecursionIsIndependentAndSymlinksDoNotEscape()throws{
        let dir=root.appendingPathComponent("watch");_=try image("a.png",in:dir);_=try image("b.png",in:dir.appendingPathComponent("child"))
        let outside=try image("outside.png")
        try FileManager.default.createSymbolicLink(at:dir.appendingPathComponent("alias.png"),withDestinationURL:outside)
        var folder=WatchedFolder(path:dir.path)
        XCTAssertEqual(FileScanner.scan(folder:folder).candidates.count,1)
        folder.recursive=true;XCTAssertEqual(FileScanner.scan(folder:folder).candidates.count,2)
    }
    func testSameBytesInDifferentFilesAreBothQueued()throws{
        let a=try image("a.png"),b=try image("b.png"),journal=try store(),folder=WatchedFolder(path:root.path)
        try enqueue(a,journal:journal,folder:folder);try enqueue(b,journal:journal,folder:folder)
        XCTAssertEqual(try journal.counts()[.pending],2)
    }
    func testSameNamesGetSuffixWithoutRenamingOriginals()throws{
        let a=try image("same.png",in:root.appendingPathComponent("one")),b=try image("same.png",in:root.appendingPathComponent("two")),c=try image("same_2.png",in:root.appendingPathComponent("three"))
        let journal=try store(),folder=WatchedFolder(path:root.path)
        for url in [a,b,c]{try enqueue(url,journal:journal,folder:folder)}
        XCTAssertEqual(Set(try journal.records().map(\.importName)),Set(["same.png","same_2.png","same_2_2.png"]))
        XCTAssertTrue(FileManager.default.fileExists(atPath:b.path))
    }
    func testRestartKeepsReceiptAndDoesNotEnqueueAgain()throws{
        let url=try image(),folder=WatchedFolder(path:root.path)
        do {let journal=try store();let id=try XCTUnwrap(enqueue(url,journal:journal,folder:folder));try journal.prepare(id:id,assetID:"photo-1");try journal.finish(id:id,assetID:"photo-1")}
        let journal=try store();XCTAssertNil(try enqueue(url,journal:journal,folder:folder));XCTAssertEqual(try journal.counts()[.imported],1)
    }
    func testUpgradeRecognizesLegacyImportsByPathAcrossReboots() async throws {
        let dir = root.appendingPathComponent("watch")
        let url = try image(in: dir), folder = WatchedFolder(path: dir.path)
        let current = try FileScanner.candidate(at: url, folderID: folder.id)
        let digest = try FileProcessor.digest(url)
        do {
            let old = try store()
            for device in [16777232, 16777229, 16777231] {
                let file = Candidate(identity: "\(device):legacy-inode-and-birth", revision: current.revision,
                                     path: url.path, folderID: folder.id, size: current.size,
                                     modified: current.modified, created: current.created)
                let id = try XCTUnwrap(old.enqueue(file, digest: digest, capture: current.created, source: "test"))
                try old.finish(id: id, assetID: "old-\(device)")
            }
        }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(root.appendingPathComponent("records.sqlite").path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "DROP TABLE folder_entries; PRAGMA user_version=1", nil,nil,nil), SQLITE_OK)
        sqlite3_close(db)
        let journal = try store(), photos = FakePhotos()
        var settings = Settings(); settings.folders = [folder]
        let engine = try SyncEngine(journal: journal, photos: photos, staging: root.appendingPathComponent("stage"), settings: settings)
        await engine.scan()
        await engine.shutdown()
        let adopted = try XCTUnwrap(journal.folderEntries().first)
        XCTAssertEqual(adopted.identity, current.identity)
        XCTAssertEqual(try journal.records().first { $0.id == adopted.receipt }?.assetID, "old-16777232")
        let calls = await photos.calls
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(try journal.records().count, 3)
    }

    func testFolderImportsOnlyAdditionsAcrossEditsMovesAndRestart() async throws {
        let dir = root.appendingPathComponent("watch"), first = try image("a.png", in: dir)
        _ = try image("b.png", in: dir)
        let photos = FakePhotos(), folder = WatchedFolder(path: dir.path)
        var settings = Settings(); settings.folders = [folder]
        let stage = root.appendingPathComponent("stage")
        do {
            let journal = try store()
            let engine = try SyncEngine(journal: journal, photos: photos, staging: stage, settings: settings)
            await engine.scan()
            try await wait { try journal.counts()[.imported] == 2 }
            await engine.shutdown()
        }
        // Existing name: an editor saved new bytes using a new inode while the app was closed.
        let replacement = try image("replacement.png", red: 70)
        try Data(contentsOf: replacement).write(to: first, options: .atomic)
        // New name: a separate copy with identical pixels must still be imported.
        let added = dir.appendingPathComponent("c.png")
        try FileManager.default.copyItem(at: first, to: added)
        try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSinceNow:-10)], ofItemAtPath:added.path)
        let journal = try store(), engine = try SyncEngine(journal: journal, photos: photos, staging: stage, settings: settings)
        await engine.scan()
        try await wait { try journal.counts()[.imported] == 3 }
        var names = await photos.names
        XCTAssertEqual(names.sorted(), ["a.png","b.png","c.png"])
        // Rename an edited file, then put a genuinely new picture at the old name before scanning.
        try FileManager.default.moveItem(at: first, to: dir.appendingPathComponent("renamed.png"))
        _ = try image("a.png", in: dir, red: 90)
        await engine.scan()
        try await wait { try journal.counts()[.imported] == 4 }
        let addedPath = FilePaths.canonical(added.path)
        try FileManager.default.removeItem(at: added)
        await engine.scan()
        try await wait { try !journal.folderEntries().contains { $0.path == addedPath } }
        _ = try image("c.png", in: dir, red: 110)
        await engine.scan()
        try await wait { try journal.counts()[.imported] == 5 }
        await engine.scan()
        await engine.shutdown()
        names = await photos.names
        XCTAssertEqual(names.sorted(), ["a.png","a_2.png","b.png","c.png","c_2.png"])
        XCTAssertEqual(try journal.records().count, 5)
    }

    func testEditWhileWaitingUsesOriginalQueueSlot() async throws {
        let dir = root.appendingPathComponent("watch"), url = try image(in: dir), journal = try store()
        let folder = WatchedFolder(path: dir.path), photos = FakePhotos()
        let firstID = try XCTUnwrap(enqueue(url, journal:journal, folder:folder))
        let changed = try image("changed.png", red: 180)
        try Data(contentsOf: changed).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSinceNow:-10)], ofItemAtPath:url.path)
        var settings = Settings(); settings.folders = [folder]
        let engine = try SyncEngine(journal:journal,photos:photos,staging:root.appendingPathComponent("stage"),settings:settings)
        await engine.scan()
        try await wait { try journal.counts()[.imported] == 1 }
        await engine.shutdown()
        let records = try journal.records()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.id, firstID)
        XCTAssertEqual(records.first?.digest, try FileProcessor.digest(changed))
    }
    func testSettingsRoundTripIncludesSeparateRecursionAndNickname()throws{
        let journal=try store();var settings=Settings(nickname:"工作 Mac")
        settings.folders=[WatchedFolder(path:"/one"),WatchedFolder(path:"/two")];settings.folders[1].recursive=true
        try journal.saveSettings(settings);XCTAssertEqual(try journal.loadSettings(),settings)
    }
    func testStagingPreservesOriginalAndDetectsChangedSource()throws{
        let url=try image(),folder=WatchedFolder(path:root.path),journal=try store(),before=try Data(contentsOf:url)
        try enqueue(url,journal:journal,folder:folder)
        let record=try XCTUnwrap(journal.records().first)
        let prepared=try FileProcessor.stage(record,in:root.appendingPathComponent("stage"))
        XCTAssertEqual(try Data(contentsOf:prepared.url),before);XCTAssertEqual(try Data(contentsOf:url),before)
        try Data("changed".utf8).write(to:url)
        XCTAssertThrowsError(try FileProcessor.stage(record,in:root.appendingPathComponent("stage")))
    }
    func testCorruptImageCannotBeMarkedImported()throws{
        let url=root.appendingPathComponent("broken.png");try Data("not a png".utf8).write(to:url)
        let c=try FileScanner.candidate(at:url,folderID:UUID())
        XCTAssertThrowsError(try FileProcessor.inspect(c,timeZone:.current))
    }
    func testOverlappingFolderSelectionUsesOneFileIdentity()throws{
        let url=try image(),journal=try store(),first=WatchedFolder(path:root.path),second=WatchedFolder(path:root.path)
        try enqueue(url,journal:journal,folder:first);XCTAssertNil(try enqueue(url,journal:journal,folder:second));XCTAssertEqual(try journal.counts()[.pending],1)
    }
    func wait(_ condition:@escaping ()async throws->Bool)async throws{
        for _ in 0..<150{if try await condition(){return};try await Task.sleep(nanoseconds:20_000_000)}
        XCTFail("Engine did not settle within three seconds")
    }
    func testEngineImportsHistoryInCaptureOrderAndOnce()async throws{
        let dir=root.appendingPathComponent("watch");_=try image("system_20261106_120000.png",in:dir);_=try image("system_20261001_120000.png",in:dir)
        let journal=try store(),photos=FakePhotos();var settings=Settings(nickname:"测试电脑");settings.folders=[WatchedFolder(path:dir.path)];try journal.saveSettings(settings)
        let engine=try SyncEngine(journal:journal,photos:photos,staging:root.appendingPathComponent("stage"),settings:settings)
        await engine.scan();try await wait{try journal.counts()[.imported]==2}
        let names=await photos.names;XCTAssertEqual(names,["system_20261001_120000.png","system_20261106_120000.png"])
        await engine.scan();try await Task.sleep(nanoseconds:50_000_000)
        let calls=await photos.calls;XCTAssertEqual(calls,1);await engine.shutdown()
    }
    func testCloudDeletionDoesNotReimportLocalFile()async throws{
        let dir=root.appendingPathComponent("watch");_=try image(in:dir)
        let journal=try store(),photos=FakePhotos();var settings=Settings();settings.folders=[WatchedFolder(path:dir.path)]
        let engine=try SyncEngine(journal:journal,photos:photos,staging:root.appendingPathComponent("stage"),settings:settings)
        await engine.scan();try await wait{try journal.counts()[.imported]==1}
        await photos.deleteAllAssets();await engine.scan();try await Task.sleep(nanoseconds:50_000_000)
        let calls=await photos.calls;XCTAssertEqual(calls,1);XCTAssertEqual(try journal.counts()[.imported],1);await engine.shutdown()
    }
    func testInterruptedCommittedImportRecoversWithoutResending()async throws{
        let url=try image(),folder=WatchedFolder(path:root.path),journal=try store()
        let id=try XCTUnwrap(enqueue(url,journal:journal,folder:folder));try journal.prepare(id:id,assetID:"committed")
        let photos=FakePhotos();await photos.seed("committed");var settings=Settings();settings.folders=[folder]
        let engine=try SyncEngine(journal:journal,photos:photos,staging:root.appendingPathComponent("stage"),settings:settings)
        await engine.scan();XCTAssertEqual(try journal.counts()[.imported],1)
        let calls=await photos.calls;XCTAssertEqual(calls,0);await engine.shutdown()
    }
    func testInterruptedUnknownImportWaitsForUserInsteadOfDuplicating()async throws{
        let url=try image(),folder=WatchedFolder(path:root.path),journal=try store()
        let id=try XCTUnwrap(enqueue(url,journal:journal,folder:folder));try journal.prepare(id:id,assetID:"unknown")
        let photos=FakePhotos();var settings=Settings();settings.folders=[folder]
        let engine=try SyncEngine(journal:journal,photos:photos,staging:root.appendingPathComponent("stage"),settings:settings)
        await engine.scan();XCTAssertEqual(try journal.counts()[.uncertain],1)
        let calls=await photos.calls;XCTAssertEqual(calls,0);await engine.shutdown()
    }
    func testFailedPhotoIsVisibleAndNotRetriedInLoop()async throws{
        let dir=root.appendingPathComponent("watch");_=try image(in:dir)
        let journal=try store(),photos=FakePhotos();await photos.setFailure(true);var settings=Settings();settings.folders=[WatchedFolder(path:dir.path)]
        let engine=try SyncEngine(journal:journal,photos:photos,staging:root.appendingPathComponent("stage"),settings:settings)
        await engine.scan();try await wait{try journal.counts()[.failed]==1};await engine.scan();try await Task.sleep(nanoseconds:50_000_000)
        let calls=await photos.calls;XCTAssertEqual(calls,1)
        await photos.setFailure(false);let record=try XCTUnwrap(journal.records().first);await engine.retry(record.id)
        try await wait{try journal.counts()[.imported]==1};await engine.shutdown()
    }
    func testPausedEngineDoesNotImport()async throws{
        let dir=root.appendingPathComponent("watch");_=try image(in:dir)
        let journal=try store(),photos=FakePhotos();var settings=Settings();settings.folders=[WatchedFolder(path:dir.path)];settings.paused=true
        let engine=try SyncEngine(journal:journal,photos:photos,staging:root.appendingPathComponent("stage"),settings:settings)
        await engine.scan();let calls=await photos.calls;XCTAssertEqual(calls,0);await engine.shutdown()
    }
    func testOwnStagingIsExcludedWhenWatchingItsParent()throws{
        let watch=root.appendingPathComponent("watch"),support=watch.appendingPathComponent("app-support")
        _=try image("real.png",in:watch);_=try image("work-copy.png",in:support.appendingPathComponent("Staging"))
        var folder=WatchedFolder(path:watch.path);folder.recursive=true
        let result=FileScanner.scan(folder:folder,excluding:[support.path])
        XCTAssertEqual(result.candidates.map{URL(fileURLWithPath:$0.path).lastPathComponent},["real.png"])
    }
    func testRemovedAndReaddedFolderRebindsPendingReceipt()async throws{
        let dir=root.appendingPathComponent("watch"),url=try image(in:dir),journal=try store(),old=WatchedFolder(path:dir.path)
        try enqueue(url,journal:journal,folder:old)
        let photos=FakePhotos();var settings=Settings();settings.folders=[WatchedFolder(path:dir.path)]
        let engine=try SyncEngine(journal:journal,photos:photos,staging:root.appendingPathComponent("stage"),settings:settings)
        await engine.scan();try await wait{try journal.counts()[.imported]==1}
        XCTAssertEqual(try journal.records().first?.folderID,settings.folders[0].id);await engine.shutdown()
    }
    func testRejectedBatchIsSplitSoGoodImagesStillImport()async throws{
        let dir=root.appendingPathComponent("watch");_=try image("bad.png",in:dir);_=try image("good.png",in:dir)
        let journal=try store(),photos=FakePhotos();await photos.rejectName("bad.png");var settings=Settings();settings.folders=[WatchedFolder(path:dir.path)]
        let engine=try SyncEngine(journal:journal,photos:photos,staging:root.appendingPathComponent("stage"),settings:settings)
        await engine.scan();try await wait{let counts=try journal.counts();return counts[.imported]==1 && counts[.failed]==1}
        let names=await photos.names;XCTAssertEqual(names,["good.png"]);await engine.shutdown()
    }
    func testCrashBeforePhotoIdentifierAllocationDoesNotBlindlyResend()async throws{
        let dir=root.appendingPathComponent("watch"),url=try image(in:dir),journal=try store(),folder=WatchedFolder(path:dir.path)
        let id=try XCTUnwrap(enqueue(url,journal:journal,folder:folder));try journal.beginBatch([id])
        let photos=FakePhotos();var settings=Settings();settings.folders=[folder]
        let engine=try SyncEngine(journal:journal,photos:photos,staging:root.appendingPathComponent("stage"),settings:settings)
        await engine.scan();XCTAssertEqual(try journal.counts()[.uncertain],1)
        let calls=await photos.calls;XCTAssertEqual(calls,0);await engine.shutdown()
    }
    func testNonNicknameSettingsUpdateDoesNotTouchAlbum()async throws{
        let journal=try store(),photos=FakePhotos()
        await photos.setCanonicalOverride("canonical-devices-album")
        var settings=Settings(nickname:"screenshot_mbp14-2023");settings.albumID="misbound-top-album";try journal.saveSettings(settings)
        let engine=try SyncEngine(journal:journal,photos:photos,staging:root.appendingPathComponent("stage"),settings:settings)
        // 启动后首次 scan 会执行 1 次自愈对账，将误绑的顶层相簿修正回 devices 下的正牌相簿
        await engine.scan()
        XCTAssertEqual(try journal.loadSettings()?.albumID,"canonical-devices-album")
        let afterStartupCalls=await photos.albumCalls
        XCTAssertEqual(afterStartupCalls,1)
        // 后续修改非昵称开关或常规空扫描不再额外调用 ensureAlbum
        settings=try XCTUnwrap(journal.loadSettings())
        settings.showMenuBarIcon=false;await engine.update(settings)
        settings.paused=true;await engine.update(settings)
        settings.paused=false;await engine.update(settings)
        try await Task.sleep(nanoseconds:80_000_000)
        let albumCalls=await photos.albumCalls
        XCTAssertEqual(albumCalls,1)
        settings.nickname="screenshot_mbp14-new";await engine.update(settings)
        try await wait{await photos.albumCalls==2}
        await engine.shutdown()
    }
    func testTransientAlbumLookupFailurePreservesBoundAlbumID()async throws{
        let dir=root.appendingPathComponent("watch");_=try image(in:dir)
        let journal=try store(),photos=FakePhotos()
        await photos.setAlbumFailure(true)
        var settings=Settings(nickname:"screenshot_mbp14-2023");settings.albumID="original-album-id";settings.folders=[WatchedFolder(path:dir.path)]
        try journal.saveSettings(settings)
        let engine=try SyncEngine(journal:journal,photos:photos,staging:root.appendingPathComponent("stage"),settings:settings)
        await engine.scan();try await Task.sleep(nanoseconds:80_000_000)
        XCTAssertEqual(try journal.loadSettings()?.albumID,"original-album-id")
        XCTAssertEqual(try journal.counts()[.pending],1)
        await photos.setAlbumFailure(false)
        await engine.scan();try await wait{try journal.counts()[.imported]==1}
        XCTAssertEqual(try journal.loadSettings()?.albumID,"original-album-id")
        await engine.shutdown()
    }
}

private actor FakePhotos:PhotoDestination{
    var calls=0
    var albumCalls=0
    var names:[String]=[]
    var assets=Set<String>()
    var shouldFail=false
    var shouldFailAlbum=false
    var canonicalOverride:String?
    var rejectedName:String?
    func authorized()async->Bool{true}
    func ensureAlbum(id:String?,name:String)async throws->String{
        albumCalls+=1
        if shouldFailAlbum{throw BridgeError("模拟照片图库暂时繁忙")}
        return canonicalOverride ?? id ?? "test-album"
    }
    func setCanonicalOverride(_ id:String?){canonicalOverride=id}
    func existingAssets(_ ids:[String])async throws->Set<String>{Set(ids).intersection(assets)}
    func importImages(_ images:[PreparedImage],albumID:String,journal:@escaping @Sendable (Int64,String)throws->Void)async throws->[Int64:String]{
        calls+=1;var result:[Int64:String]=[:]
        for image in images{let id=UUID().uuidString;try journal(image.record.id,id);result[image.record.id]=id}
        if let rejectedName,images.contains(where:{$0.record.importName==rejectedName}){throw RejectedPhotoTransaction("模拟不支持的图片")}
        if shouldFail{throw RejectedPhotoTransaction("模拟照片服务失败")}
        for image in images{names.append(image.record.importName)};assets.formUnion(result.values);return result
    }
    func seed(_ id:String){assets.insert(id)}
    func deleteAllAssets(){assets=[]}
    func setFailure(_ on:Bool){shouldFail=on}
    func setAlbumFailure(_ on:Bool){shouldFailAlbum=on}
    func rejectName(_ name:String){rejectedName=name}
}
