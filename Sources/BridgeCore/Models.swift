import Foundation
import Darwin

public enum FilePaths {
    public static func canonical(_ path:String)->String {
        guard let pointer=realpath(path,nil) else{return URL(fileURLWithPath:path).standardizedFileURL.path}
        defer{free(pointer)}
        return String(cString:pointer)
    }
}

public struct WatchedFolder: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var path: String
    public var bookmark: Data?
    public var recursive: Bool
    public var screenshotDevice: String?
    public var enabled: Bool
    func includes(_ file: String) -> Bool {
        let parent = URL(fileURLWithPath: file).deletingLastPathComponent().path
        return parent == path || (recursive && parent.hasPrefix(path.hasSuffix("/") ? path : path + "/"))
    }
    public init(path: String, bookmark: Data? = nil, recursive: Bool = false) {
        self.id = UUID(); self.path = FilePaths.canonical(path); self.bookmark = bookmark
        self.recursive = recursive; self.enabled = true
    }
}

public struct Settings: Codable, Equatable, Sendable {
    public var nickname: String
    public var albumID: String?
    public var timeZoneID: String
    public var folders: [WatchedFolder]
    public var paused: Bool
    public var loginWanted: Bool
    public var showWindowAtLogin: Bool
    public var showMenuBarIcon: Bool
    public init(nickname: String = Host.current().localizedName ?? "我的 Mac") {
        self.nickname = nickname; albumID = nil
        timeZoneID = TimeZone.current.identifier
        folders = []; paused = false; loginWanted = true
        showWindowAtLogin = false; showMenuBarIcon = true
    }
    private enum CodingKeys: String, CodingKey {
        case nickname, albumID, timeZoneID, folders, paused, loginWanted
        case showWindowAtLogin, showMenuBarIcon
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        nickname = try values.decode(String.self, forKey: .nickname)
        albumID = try values.decodeIfPresent(String.self, forKey: .albumID)
        timeZoneID = try values.decode(String.self, forKey: .timeZoneID)
        folders = try values.decode([WatchedFolder].self, forKey: .folders)
        paused = try values.decode(Bool.self, forKey: .paused)
        loginWanted = try values.decode(Bool.self, forKey: .loginWanted)
        // Existing installations have neither key. Keep all prior settings and
        // receipts, with the intended quiet login and visible menu icon defaults.
        showWindowAtLogin = try values.decodeIfPresent(Bool.self, forKey: .showWindowAtLogin) ?? false
        showMenuBarIcon = try values.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? true
    }
    public var albumName: String { nickname.trimmingCharacters(in: .whitespacesAndNewlines) }
}

public struct Candidate: Sendable {
    public let identity: String
    public let revision: String
    public let path: String
    public let folderID: UUID
    public let size: Int64
    public let modified: Date
    public let created: Date
}

public enum ImportState: String, Codable, Sendable {
    case pending, committing, imported, failed, uncertain, ignored
    public var label: String {
        switch self {
        case .pending: return "等待导入"
        case .committing: return "正在确认"
        case .imported: return "已导入"
        case .failed: return "导入失败"
        case .uncertain: return "结果待核对"
        case .ignored: return "已记录"
        }
    }
}

public struct ImportRecord: Identifiable, Sendable {
    public let id: Int64
    public let identity: String
    public let revision: String
    public let path: String
    public let folderID: UUID
    public let digest: String
    public let importName: String
    public let captureDate: Date
    public let dateSource: String
    public let discovered: Date
    public let state: ImportState
    public let assetID: String?
    public let message: String
    public let attempts: Int
}

public struct PreparedImage: Sendable {
    public let record: ImportRecord
    public let url: URL
}

public struct EngineSnapshot: Sendable {
    public var imported = 0
    public var pending = 0
    public var attention = 0
    public var busy = false
    public var scanning = false
    public var lastScan: Date?
    public var message = "添加文件夹，开始连接你的图片与相册"
    public var folderMessages: [UUID: String] = [:]
    public var recent: [ImportRecord] = []
    public init() {}
}

public struct BridgeError: LocalizedError, Sendable {
    public let text: String
    public init(_ text: String) { self.text = text }
    public var errorDescription: String? { text }
}
public struct RejectedPhotoTransaction: LocalizedError, Sendable {
    public let text:String
    public init(_ text:String){self.text=text}
    public var errorDescription:String?{text}
}

public protocol PhotoDestination: Sendable {
    func authorized() async -> Bool
    func ensureAlbum(id: String?, name: String) async throws -> String
    func importImages(_ images: [PreparedImage], albumID: String,
                      journal: @escaping @Sendable (Int64, String) throws -> Void) async throws -> [Int64: String]
    func existingAssets(_ ids: [String]) async throws -> Set<String>
}
