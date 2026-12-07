import Foundation
import Darwin
import CryptoKit
import ImageIO
import AVFoundation
import UniformTypeIdentifiers

public struct ScanResult: Sendable {
    public var candidates: [Candidate] = []
    public var errors: [String] = []
    public var downloading = 0
    public init() {}
}

public enum FileScanner {
    // Darwin's UF_DATALESS is not exported by every Swift SDK overlay.
    private static let datalessFlag: UInt32 = 0x40000000
    public static func candidate(at url: URL, folderID: UUID) throws -> Candidate {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { throw BridgeError("文件不存在或不是普通文件") }
        guard st.st_flags & datalessFlag == 0 else { throw BridgeError("文件尚未下载到本机") }
        // st_dev identifies this mount session and can change after a reboot.
        let volume = try url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLKey])
        let volumeKey: String
        if let uuid = volume.volumeUUIDString, !uuid.isEmpty {
            volumeKey = "volume-" + uuid.lowercased()
        } else if let mount = volume.volume {
            volumeKey = "mount-" + Data(mount.standardizedFileURL.path.utf8).base64EncodedString()
        } else {
            throw BridgeError("暂时无法识别图片所在磁盘，稍后会重新检查")
        }
        let identity = "\(volumeKey):\(st.st_ino):\(st.st_birthtimespec.tv_sec):\(st.st_birthtimespec.tv_nsec)"
        let revision = "\(st.st_size):\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec)"
        return Candidate(identity:identity,revision:revision,path:FilePaths.canonical(url.path),folderID:folderID,size:st.st_size,
                         modified:Date(timeIntervalSince1970:Double(st.st_mtimespec.tv_sec)+Double(st.st_mtimespec.tv_nsec)/1e9),
                         created:Date(timeIntervalSince1970:Double(st.st_birthtimespec.tv_sec)+Double(st.st_birthtimespec.tv_nsec)/1e9))
    }
    public static func scan(folder: WatchedFolder, excluding:[String] = []) -> ScanResult {
        var result = ScanResult()
        let root = URL(fileURLWithPath:FilePaths.canonical(folder.path))
        let excluded=excluding.map{FilePaths.canonical($0)}
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath:folder.path,isDirectory:&isDir), isDir.boolValue else {
            result.errors.append("文件夹暂不可用，连接后会继续检查"); return result
        }
        let options: FileManager.DirectoryEnumerationOptions = folder.recursive
            ? [.skipsHiddenFiles,.skipsPackageDescendants] : [.skipsHiddenFiles,.skipsPackageDescendants,.skipsSubdirectoryDescendants]
        guard let enumerator = FileManager.default.enumerator(at:root,includingPropertiesForKeys:[.isSymbolicLinkKey,.isPackageKey],options:options,errorHandler:{ url,error in
            result.errors.append("\(url.lastPathComponent)：\(error.localizedDescription)"); return true
        }) else { result.errors.append("无法读取文件夹，请重新选择授权"); return result }
        for case let url as URL in enumerator {
            if excluded.contains(where:{url.path==$0 || url.path.hasPrefix($0+"/")}){enumerator.skipDescendants();continue}
            if let values = try? url.resourceValues(forKeys:[.isSymbolicLinkKey,.isPackageKey]) {
                // NSDirectoryEnumerator never follows symbolic links. Calling
                // skipDescendants on a file would skip the next directory too.
                if values.isSymbolicLink == true {continue}
                if values.isPackage == true {continue}
            }
            let recording = folder.screenshotDevice != nil && url.pathExtension.lowercased() == "mov"
            guard recording || UTType(filenameExtension:url.pathExtension)?.conforms(to:.image) == true else { continue }
            do {
                var source = url
                if let device = folder.screenshotDevice {
                    _ = try candidate(at:url,folderID:folder.id)
                    source = try ScreenshotNames.normalize(url, device:device)
                }
                result.candidates.append(try candidate(at:source,folderID:folder.id))
            }
            catch {
                var st = stat()
                if lstat(url.path,&st)==0, st.st_flags & datalessFlag != 0 {
                    result.downloading += 1
                    try? FileManager.default.startDownloadingUbiquitousItem(at:url)
                } else { result.errors.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
            }
        }
        return result
    }
}

public struct CaptureTime: Sendable {
    public let date: Date
    public let source: String
}

public enum DateResolver {
    public static func filenameDate(_ name: String, timeZone: TimeZone) -> Date? {
        let patterns = [
            #"(20\d{2})(\d{2})(\d{2})[_ -](\d{2})(\d{2})(\d{2})(?!\d)"#,
            #"(20\d{2})[-_./年](\d{1,2})[-_./月](\d{1,2})日?[\s_T-]+(?:at\s+)?(\d{1,2})[.:时_-](\d{2})[.:分_-](\d{2})秒?\s*(AM|PM|上午|下午)?"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern:pattern,options:.caseInsensitive), let match = regex.firstMatch(in:name,range:NSRange(name.startIndex...,in:name)) else { continue }
            func value(_ index:Int) -> String? {
                guard index < match.numberOfRanges, let range=Range(match.range(at:index),in:name) else { return nil }
                return String(name[range])
            }
            guard let y=Int(value(1) ?? ""),let m=Int(value(2) ?? ""),let d=Int(value(3) ?? ""),var hour=Int(value(4) ?? ""),let min=Int(value(5) ?? ""),let sec=Int(value(6) ?? "") else { continue }
            if let period=value(7)?.uppercased(), !period.isEmpty {
                guard (1...12).contains(hour) else { continue }
                hour %= 12
                if period == "PM" || period == "下午" { hour += 12 }
            }
            guard (1...12).contains(m),(1...31).contains(d),(0...23).contains(hour),(0...59).contains(min),(0...59).contains(sec) else { continue }
            var calendar=Calendar(identifier:.gregorian);calendar.timeZone=timeZone
            let components=DateComponents(year:y,month:m,day:d,hour:hour,minute:min,second:sec)
            guard let date=calendar.date(from:components) else { continue }
            let back=calendar.dateComponents([.year,.month,.day,.hour,.minute,.second],from:date)
            guard back.year==y,back.month==m,back.day==d,back.hour==hour,back.minute==min,back.second==sec else { continue }
            return date
        }
        return nil
    }
    public static func resolve(url:URL, fallback:Date, timeZone:TimeZone, properties:[CFString:Any]) -> CaptureTime {
        if let date=filenameDate(url.lastPathComponent,timeZone:timeZone) { return CaptureTime(date:date,source:"文件名中的截图时间") }
        let exif=properties[kCGImagePropertyExifDictionary] as? [String:Any]
        let tiff=properties[kCGImagePropertyTIFFDictionary] as? [String:Any]
        if let text=(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String) ?? (tiff?[kCGImagePropertyTIFFDateTime as String] as? String) {
            let formatter=DateFormatter();formatter.locale=Locale(identifier:"en_US_POSIX");formatter.isLenient=false
            formatter.timeZone=timeZone
            if let offset=exif?["OffsetTimeOriginal"] as? String {
                formatter.dateFormat="yyyy:MM:dd HH:mm:ssXXXXX"
                if let date=formatter.date(from:text+offset) { return CaptureTime(date:date,source:"图片内的原始拍摄时间") }
            }
            formatter.dateFormat="yyyy:MM:dd HH:mm:ss"
            if let date=formatter.date(from:text) { return CaptureTime(date:date,source:"图片内的原始拍摄时间") }
        }
        return CaptureTime(date:fallback,source:"文件创建时间（未找到截图时间）")
    }
}

public enum FileProcessor {
    public static func digest(_ url:URL) throws -> String {
        let handle=try FileHandle(forReadingFrom:url);defer {try? handle.close()}
        var hasher=SHA256()
        while let data=try handle.read(upToCount:1024*1024), !data.isEmpty { hasher.update(data:data) }
        return hasher.finalize().map {String(format:"%02x",$0)}.joined()
    }
    public static func inspect(_ candidate:Candidate,timeZone:TimeZone) throws -> (String,CaptureTime) {
        let url=URL(fileURLWithPath:candidate.path)
        let props: [CFString: Any]
        if url.pathExtension.lowercased() == "mov" {
            guard !AVURLAsset(url:url).tracks(withMediaType:.video).isEmpty else {throw BridgeError("录屏尚未写完或无法读取")}
            props = [:]
        } else {
            guard let image=CGImageSourceCreateWithURL(url as CFURL,nil),CGImageSourceGetStatus(image) == .statusComplete,
                  let metadata=CGImageSourceCopyPropertiesAtIndex(image,0,nil) as? [CFString:Any],
                  (metadata[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0 > 0,
                  (metadata[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0 > 0 else { throw BridgeError("图片尚未写完，或图片格式无法读取") }
            props = metadata
        }
        let hash=try digest(url)
        let after=try FileScanner.candidate(at:url,folderID:candidate.folderID)
        guard after.identity==candidate.identity,after.revision==candidate.revision else { throw BridgeError("图片正在写入，稍后会重新检查") }
        return (hash,DateResolver.resolve(url:url,fallback:candidate.created,timeZone:timeZone,properties:props))
    }
    public static func stage(_ record:ImportRecord,in directory:URL) throws -> PreparedImage {
        let source=URL(fileURLWithPath:record.path)
        let current=try FileScanner.candidate(at:source,folderID:record.folderID)
        guard current.identity==record.identity,current.revision==record.revision else { throw BridgeError("源文件已变化，请点“立即检查”导入当前版本") }
        let targetDir=directory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:targetDir,withIntermediateDirectories:true)
        let target=targetDir.appendingPathComponent(source.lastPathComponent)
        do {
            try FileManager.default.copyItem(at:source,to:target)
            guard try digest(target)==record.digest else { throw BridgeError("图片在读取过程中发生变化，已停止这次导入") }
            return PreparedImage(record:record,url:target)
        } catch { try? FileManager.default.removeItem(at:targetDir);throw error }
    }
}
