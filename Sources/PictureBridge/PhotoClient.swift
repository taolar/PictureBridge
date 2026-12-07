import Foundation
import Photos
import BridgeCore

actor PhotoClient: PhotoDestination {
    private var albumBusy = false
    private var albumWaiters: [CheckedContinuation<Void, Never>] = []

    /// 串行化相簿查找与创建，消除 actor 在 await performChanges 挂起点被并发重入导致重复建相簿的问题
    private func acquireAlbumLock() async {
        if !albumBusy {
            albumBusy = true
            return
        }
        await withCheckedContinuation { albumWaiters.append($0) }
    }

    private func releaseAlbumLock() {
        if albumWaiters.isEmpty {
            albumBusy = false
        } else {
            let next = albumWaiters.removeFirst()
            next.resume()
        }
    }

    func authorized() async -> Bool { PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized }

    /// 按标识符查询相簿，带退避重试与 PhotoKit 读通道健康检查，防止底层 CoreData 瞬时繁忙（如 Code=134070）返回空结果导致误建相簿
    private func fetchAlbumWithRetry(id: String) async throws -> PHAssetCollection? {
        let delays: [UInt64] = [0, 250_000_000, 600_000_000]
        for delay in delays {
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            if let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
                return album
            }
        }
        let libraryHealthy = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum,
            subtype: .smartAlbumUserLibrary,
            options: nil
        ).firstObject != nil
        guard libraryHealthy else {
            throw BridgeError("照片图库暂时繁忙，稍后会自动重试")
        }
        return nil
    }

    /// 查找顶层 devices 文件夹（兼容精确小写与大小写不敏感匹配）
    private func findDevicesFolder() -> PHCollectionList? {
        var exact: PHCollectionList?
        var fallback: PHCollectionList?
        PHCollectionList.fetchTopLevelUserCollections(with: nil).enumerateObjects { collection, _, stop in
            guard let folder = collection as? PHCollectionList,
                  let title = folder.localizedTitle else { return }
            if title == "devices" {
                exact = folder
                stop.pointee = true
            } else if fallback == nil, title.caseInsensitiveCompare("devices") == .orderedSame {
                fallback = folder
            }
        }
        return exact ?? fallback
    }

    private func albumsInFolder(_ folder: PHCollectionList) -> [PHAssetCollection] {
        var result: [PHAssetCollection] = []
        PHCollection.fetchCollections(in: folder, options: nil).enumerateObjects { item, _, _ in
            if let album = item as? PHAssetCollection { result.append(album) }
        }
        return result
    }

    private func bestMatchingAlbum(named name: String, in collections: [PHAssetCollection]) -> PHAssetCollection? {
        let candidates = collections.filter { $0.localizedTitle == name && $0.canPerform(.addContent) }
        return candidates.max {
            PHAsset.fetchAssets(in: $0, options: nil).count < PHAsset.fetchAssets(in: $1, options: nil).count
        }
    }

    /// 优先在 devices 文件夹内查找同名可写相簿，其次在全局普通用户相簿中查找，避免重复创建同名相簿
    private func findExistingAlbum(named name: String, in devicesFolder: PHCollectionList?) -> PHAssetCollection? {
        if let devicesFolder, let matched = bestMatchingAlbum(named: name, in: albumsInFolder(devicesFolder)) {
            return matched
        }
        var regularAlbums: [PHAssetCollection] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil).enumerateObjects { album, _, _ in
            regularAlbums.append(album)
        }
        return bestMatchingAlbum(named: name, in: regularAlbums)
    }

    /// 将误建在顶层的同名副本无损归并进 devices 下的规范相簿，逐张校验 100% 到位后删除顶层空壳
    private func mergeDuplicateIntoCanonical(duplicate: PHAssetCollection, canonical: PHAssetCollection) async throws {
        guard duplicate.localIdentifier != canonical.localIdentifier,
              canonical.canPerform(.addContent) else { return }
        let sort = PHFetchOptions()
        sort.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let dupAssets = PHAsset.fetchAssets(in: duplicate, options: sort)
        var targetIDs = Set<String>()
        PHAsset.fetchAssets(in: canonical, options: nil).enumerateObjects { asset, _, _ in
            targetIDs.insert(asset.localIdentifier)
        }
        var toAdd: [PHAsset] = []
        var sourceIDs: [String] = []
        dupAssets.enumerateObjects { asset, _, _ in
            sourceIDs.append(asset.localIdentifier)
            if !targetIDs.contains(asset.localIdentifier) { toAdd.append(asset) }
        }
        if !toAdd.isEmpty {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCollectionChangeRequest(for: canonical)?.addAssets(toAdd as NSArray)
            }
        }
        var verifiedIDs = Set<String>()
        PHAsset.fetchAssets(in: canonical, options: nil).enumerateObjects { asset, _, _ in
            verifiedIDs.insert(asset.localIdentifier)
        }
        guard Set(sourceIDs).isSubset(of: verifiedIDs) else { return }
        if duplicate.canPerform(.delete) {
            try? await PHPhotoLibrary.shared().performChanges {
                PHAssetCollectionChangeRequest.deleteAssetCollections([duplicate] as NSArray)
            }
        }
    }

    /// 清理顶层散落的 0 张照片同名 screenshot_* 空壳相簿（仅在 devices 下已有正牌同名相簿时执行）
    private func cleanEmptyTopLevelScreenshotDuplicates(named name: String, keeping canonicalID: String) async {
        guard name.hasPrefix("screenshot_") else { return }
        var emptyDuplicates: [PHAssetCollection] = []
        PHCollectionList.fetchTopLevelUserCollections(with: nil).enumerateObjects { item, _, _ in
            guard let album = item as? PHAssetCollection,
                  album.localIdentifier != canonicalID,
                  album.localizedTitle == name,
                  album.canPerform(.delete),
                  PHAsset.fetchAssets(in: album, options: nil).count == 0 else { return }
            emptyDuplicates.append(album)
        }
        guard !emptyDuplicates.isEmpty else { return }
        try? await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest.deleteAssetCollections(emptyDuplicates as NSArray)
        }
    }

    func ensureAlbum(id: String?, name: String) async throws -> String {
        await acquireAlbumLock()
        defer { releaseAlbumLock() }

        guard await authorized() else { throw BridgeError("照片图库权限未授权，请在设置中允许访问") }

        let devicesFolder = findDevicesFolder()
        let folderAlbums = devicesFolder.map(albumsInFolder) ?? []
        let canonicalInDevices = bestMatchingAlbum(named: name, in: folderAlbums)

        if let id, let album = try await fetchAlbumWithRetry(id: id) {
            // 用户主动修改了相簿昵称：直接对当前绑定相簿改名
            if album.localizedTitle != name {
                guard album.canPerform(.rename) else { throw BridgeError("无法修改这台 Mac 的相簿名") }
                try await PHPhotoLibrary.shared().performChanges { PHAssetCollectionChangeRequest(for: album)?.title = name }
                return id
            }
            // 自愈：若当前绑定的是散落在 devices 文件夹之外的同名副本，而 devices 内已有正牌同名相簿，则自动归并并切回正牌相簿
            let inDevices = folderAlbums.contains { $0.localIdentifier == album.localIdentifier }
            if let canonical = canonicalInDevices, !inDevices, canonical.localIdentifier != album.localIdentifier {
                try? await mergeDuplicateIntoCanonical(duplicate: album, canonical: canonical)
                await cleanEmptyTopLevelScreenshotDuplicates(named: name, keeping: canonical.localIdentifier)
                return canonical.localIdentifier
            }
            if let canonical = canonicalInDevices, canonical.localIdentifier == album.localIdentifier {
                await cleanEmptyTopLevelScreenshotDuplicates(named: name, keeping: canonical.localIdentifier)
            }
            return id
        }

        if let existing = findExistingAlbum(named: name, in: devicesFolder) {
            await cleanEmptyTopLevelScreenshotDuplicates(named: name, keeping: existing.localIdentifier)
            return existing.localIdentifier
        }

        var identifier: String?
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
            let placeholder = request.placeholderForCreatedAssetCollection
            identifier = placeholder.localIdentifier
            if let folder = devicesFolder, folder.canPerform(.addContent) {
                PHCollectionListChangeRequest(for: folder)?.addChildCollections([placeholder] as NSArray)
            }
        }
        guard let identifier, try await fetchAlbumWithRetry(id: identifier) != nil else {
            throw BridgeError("相簿创建后未能核对成功，请稍后重试")
        }
        return identifier
    }

    func existingAssets(_ ids: [String]) async throws -> Set<String> {
        guard await authorized() else { throw BridgeError("无法核对照片图库，请检查照片访问权限") }
        if ids.isEmpty { return [] }
        var result = Set<String>()
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
            result.insert(asset.localIdentifier)
        }
        return result
    }

    func importImages(_ images: [PreparedImage], albumID: String, journal: @escaping @Sendable (Int64, String) throws -> Void) async throws -> [Int64: String] {
        guard await authorized() else { throw RejectedPhotoTransaction("照片图库权限已改变，请重新授权") }
        guard let album = try? await fetchAlbumWithRetry(id: albumID),
              album.canPerform(.addContent) else {
            throw RejectedPhotoTransaction("目标相簿不可用，请点“立即检查”重新连接")
        }
        do { for image in images { try PNGUploadCopy.prepare(image, albumID: albumID) } }
        catch { throw RejectedPhotoTransaction(error.localizedDescription) }
        var ids: [Int64: String] = [:]
        var receiptError: Error?
        do {
            try await PHPhotoLibrary.shared().performChanges {
                var placeholders: [PHObjectPlaceholder] = []
                for image in images {
                    let request = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = false
                    options.originalFilename = image.record.importName
                    let resourceType: PHAssetResourceType = image.url.pathExtension.lowercased() == "mov" ? .video : .photo
                    request.addResource(with: resourceType, fileURL: image.url, options: options)
                    request.creationDate = image.record.captureDate
                    guard let placeholder = request.placeholderForCreatedAsset else { receiptError = BridgeError("苹果未返回照片标识"); return }
                    do { try journal(image.record.id, placeholder.localIdentifier) }
                    catch { receiptError = error; return }
                    ids[image.record.id] = placeholder.localIdentifier
                    placeholders.append(placeholder)
                }
                PHAssetCollectionChangeRequest(for: album)?.addAssets(placeholders as NSArray)
            }
        } catch {
            if let receiptError { throw receiptError }
            throw RejectedPhotoTransaction(error.localizedDescription)
        }
        if let receiptError { throw receiptError }
        guard ids.count == images.count else { throw BridgeError("本批导入结果不完整，请核对后重试") }
        return ids
    }
}
