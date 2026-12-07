import Foundation
import Photos

/// Explicit, read-only maintenance mode. Runs before the sync engine starts.
/// It neither requests new permissions nor submits any Photos changes.
enum ImportDiagnostics {
    static let flag = "--inspect-import-collections"

    static func run(arguments: [String]) -> Int32 {
        do {
            let text = try report(collectionIDs: Array(arguments.dropFirst(2)))
            print(text)
            return 0
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    static func report(collectionIDs: [String] = [], assetIDs: [String] = []) throws -> String {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized else {
            throw NSError(domain: "PictureBridge.ImportDiagnostics", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Photos read access is not authorized"])
        }
        var requestedIDs = Set(collectionIDs)
        // Only inspect albums containing this app's own imported assets.
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: assetIDs, options: nil)
        assets.enumerateObjects { asset, _, _ in
            PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
                .enumerateObjects { collection, _, _ in requestedIDs.insert(collection.localIdentifier) }
        }
        let imported = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumImported, options: nil)
        // Fetch separately: mixing identifier entity codes can invalidate a fetch.
        let requested = requestedIDs.sorted().map {
            PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [$0], options: nil)
        }
        func describe(_ result: PHFetchResult<PHAssetCollection>) -> [[String: Any]] {
            var rows: [[String: Any]] = []
            result.enumerateObjects { collection, _, _ in
                rows.append([
                    "id": collection.localIdentifier,
                    "class": NSStringFromClass(type(of: collection)),
                    "type": collection.assetCollectionType.rawValue,
                    "subtype": collection.assetCollectionSubtype.rawValue,
                    "canRemoveContentWithoutDeletingPhotos": collection.canPerform(.removeContent),
                    "canDeleteCollection": collection.canPerform(.delete),
                    "canAddContent": collection.canPerform(.addContent),
                    "canRename": collection.canPerform(.rename),
                    "assetCount": PHAsset.fetchAssets(in: collection, options: nil).count
                ])
            }
            return rows
        }
        let report: [String: Any] = [
            "readOnly": true,
            "requestedIDs": requestedIDs.sorted(),
            "inspectedAssetCount": assets.count,
            "importedCollections": describe(imported),
            "requestedCollections": requested.flatMap(describe)
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}
