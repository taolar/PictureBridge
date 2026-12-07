import Foundation
import Photos

enum OriginalExport {
    static func run(_ arguments: [String]) throws {
        func failure(_ reason: String) -> NSError {
            NSError(domain:"PictureBridge.Export",code:1,userInfo:[NSLocalizedDescriptionKey:reason])
        }
        guard arguments.count == 4, PHPhotoLibrary.authorizationStatus(for:.readWrite) == .authorized,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers:[arguments[2]],options:nil).firstObject else {
            throw failure("需要一个可读取的照片标识和一个已存在的导出目录")
        }
        let dir = URL(fileURLWithPath:arguments[3],isDirectory:true)
        guard try dir.resourceValues(forKeys:[.isDirectoryKey]).isDirectory == true else { throw failure("导出目录不存在") }
        let type: PHAssetResourceType = asset.mediaType == .video ? .video : .photo
        let originals = PHAssetResource.assetResources(for:asset).filter{$0.type == type}
        guard originals.count == 1, let resource = originals.first else {throw failure("无法确定原始资源")}
        let name = resource.originalFilename
        guard !name.isEmpty, name != ".", name != "..", (name as NSString).lastPathComponent == name else {throw failure("原始文件名无法导出")}
        let target = dir.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath:target.path) else {throw failure("导出目录已有同名文件")}
        let temporary = dir.appendingPathComponent(".picturebridge-export-" + UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:temporary)}
        let options = PHAssetResourceRequestOptions();options.isNetworkAccessAllowed = true
        let wait = DispatchSemaphore(value:0)
        var problem:Error?
        PHAssetResourceManager.default().writeData(for:resource,toFile:temporary,options:options) {error in problem=error;wait.signal()}
        wait.wait()
        if let problem {throw problem}
        try FileManager.default.moveItem(at:temporary,to:target)
        print(target.path)
    }
}
