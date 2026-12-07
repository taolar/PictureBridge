import Foundation
import Darwin

/// Opt-in Finder naming for screenshot folders managed by this Mac.
enum ScreenshotNames {
    static func normalize(_ url: URL, device: String) throws -> URL {
        guard device.range(of: #"^[a-z0-9]+-[0-9]{4}$"#, options: .regularExpression) != nil else {
            throw BridgeError("截图设备名格式无效")
        }
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.lowercased()
        let lower = name.lowercased()
        guard ["png", "mov"].contains(ext) else { return url }
        let kind: String
        if ext == "mov" {
            kind = "screenrecord"
        } else if lower.contains("snipaste") {
            kind = "snipaste"
        } else if lower.contains("touchbar") || lower.hasPrefix("触控栏") || lower.hasPrefix("touch bar") {
            kind = "touchbar"
        } else if lower.hasPrefix(device + "_system") || lower.hasPrefix("system_") || lower.hasPrefix("截屏") || lower.hasPrefix("screenshot") || lower.hasPrefix("screen shot") || lower.hasPrefix("屏幕快照") {
            kind = "system"
        } else {
            return url
        }
        let prefix = device + "_" + kind + "_"
        if name.hasPrefix(prefix), url.pathExtension == ext,
           String(name.dropFirst(prefix.count)).range(of: #"^\d{8}-\d{6}(?:_[0-9]+)?$"#,options:.regularExpression) != nil { return url }
        // macOS may put the day period before the hour in a localized filename.
        let reordered = name.replacingOccurrences(of: #"(上午|下午|AM|PM)\s*(\d{1,2}[.:]\d\d[.:]\d\d)"#, with: "$2 $1", options: [.regularExpression,.caseInsensitive])
        let dateName = reordered.replacingOccurrences(of: #"(\d{4}-\d\d-\d\d)_(\d\d)-(\d\d)-(\d\d)"#,with:"$1 $2.$3.$4",options:.regularExpression)
        guard let date = DateResolver.filenameDate(dateName,timeZone:.current) else {return url}
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX");formatter.timeZone = .current;formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stem = prefix + formatter.string(from:date)
        var ordinal = 1
        while true {
            let filename = stem + (ordinal == 1 ? "" : "_\(ordinal)") + "." + ext
            let target = url.deletingLastPathComponent().appendingPathComponent(filename)
            if renamex_np(url.path,target.path,UInt32(RENAME_EXCL)) == 0 {return target}
            if errno != EEXIST {throw BridgeError("截图改名失败：" + String(cString:strerror(errno)))}
            ordinal += 1
        }
    }
}
