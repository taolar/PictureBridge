import Foundation
import Photos
import BridgeCore

/// 维护模式：支持将单个或多个（逗号分隔）重复相簿中的资源安全归并回目标相簿、更新本机绑定 albumID，并在核验无误后移除多余空壳相簿（绝不删除任何照片资源）
enum AlbumMaintenance {
    static let flag = "--merge-album"

    static func run(arguments: [String]) -> Never {
        Task {
            let reportPath = arguments.count >= 5 ? arguments[4] : nil
            do {
                let output = try await execute(arguments: arguments)
                if let reportPath {
                    try output.write(to: URL(fileURLWithPath: reportPath), atomically: true, encoding: .utf8)
                }
                print(output)
                exit(0)
            } catch {
                let message = "{\"ok\":false,\"error\":\(jsonString(error.localizedDescription))}\n"
                if let reportPath {
                    try? message.write(to: URL(fileURLWithPath: reportPath), atomically: true, encoding: .utf8)
                }
                fputs(message, stderr)
                exit(1)
            }
        }
        RunLoop.main.run()
        exit(1)
    }

    private static func jsonString(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data("[\"\"]".utf8)
        let raw = String(decoding: data, as: UTF8.self)
        return String(raw.dropFirst().dropLast())
    }

    private static func assetIDSet(in album: PHAssetCollection) -> Set<String> {
        var ids = Set<String>()
        PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in
            ids.insert(asset.localIdentifier)
        }
        return ids
    }

    private static func execute(arguments: [String]) async throws -> String {
        guard arguments.count >= 4 else {
            throw BridgeError("用法：PictureBridge --merge-album <源相簿ID[,源相簿ID2,...]> <目标相簿ID> [输出JSON路径]")
        }
        let sourceIDs = arguments[2].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let targetID = arguments[3]
        guard !sourceIDs.isEmpty, !sourceIDs.contains(targetID) else {
            throw BridgeError("源相簿列表不能为空，且不能包含目标相簿自身标识")
        }
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
            throw BridgeError("照片图库读写权限未授权")
        }
        guard let targetAlbum = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [targetID], options: nil).firstObject,
              targetAlbum.canPerform(.addContent) else {
            throw BridgeError("未找到可写入的目标相簿：\(targetID)")
        }

        var movedIDs: [String] = []
        var deletedSources: [String] = []
        var deleteNotes: [String: String] = [:]

        for sourceID in sourceIDs {
            guard let sourceAlbum = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [sourceID], options: nil).firstObject else {
                deletedSources.append(sourceID)
                continue
            }
            let sortOptions = PHFetchOptions()
            sortOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            let sourceFetch = PHAsset.fetchAssets(in: sourceAlbum, options: sortOptions)
            let existingTargetIDs = assetIDSet(in: targetAlbum)
            var toAdd: [PHAsset] = []
            var allSourceIDs: [String] = []
            sourceFetch.enumerateObjects { asset, _, _ in
                allSourceIDs.append(asset.localIdentifier)
                if !existingTargetIDs.contains(asset.localIdentifier) {
                    toAdd.append(asset)
                }
            }
            if !toAdd.isEmpty {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCollectionChangeRequest(for: targetAlbum)?.addAssets(toAdd as NSArray)
                }
                movedIDs.append(contentsOf: toAdd.map(\.localIdentifier))
            }
            let verifiedTargetIDs = assetIDSet(in: targetAlbum)
            let missing = Set(allSourceIDs).subtracting(verifiedTargetIDs)
            guard missing.isEmpty else {
                throw BridgeError("源相簿 \(sourceID) 中仍有 \(missing.count) 张图片未确认进入目标相簿，已中止删除")
            }

            if sourceAlbum.canPerform(.delete) {
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetCollectionChangeRequest.deleteAssetCollections([sourceAlbum] as NSArray)
                    }
                    if PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [sourceID], options: nil).firstObject == nil {
                        deletedSources.append(sourceID)
                    } else {
                        deleteNotes[sourceID] = "删除调用已完成，但图库中仍能查到该相簿"
                    }
                } catch {
                    deleteNotes[sourceID] = error.localizedDescription
                }
            } else {
                deleteNotes[sourceID] = "该相簿不支持通过 PhotoKit 直接删除"
            }
        }

        // 若本机收据数据库中的 albumID 指向任一源相簿，自动修正回目标相簿
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PictureBridge", isDirectory: true)
        let journal = try Journal(url: support.appendingPathComponent("receipts.sqlite"))
        var updatedSettingsAlbumID = ""
        if var settings = try journal.loadSettings() {
            if let current = settings.albumID, sourceIDs.contains(current) {
                settings.albumID = targetID
                try journal.saveSettings(settings)
            }
            updatedSettingsAlbumID = settings.albumID ?? ""
        }

        let finalTargetCount = PHAsset.fetchAssets(in: targetAlbum, options: nil).count
        let payload: [String: Any] = [
            "ok": true,
            "sourceIDs": sourceIDs,
            "targetID": targetID,
            "movedAssetIDs": movedIDs,
            "movedCount": movedIDs.count,
            "finalTargetAssetCount": finalTargetCount,
            "deletedSourceIDs": deletedSources,
            "deletedCount": deletedSources.count,
            "deleteNotes": deleteNotes,
            "settingsAlbumID": updatedSettingsAlbumID
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}
