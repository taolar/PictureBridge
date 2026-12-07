import Foundation
import CryptoKit

/// Gives each staged PNG its own cloud resource identity without re-encoding.
/// This prevents reuse of an older resource's import metadata in observed iCloud
/// behavior; it is not an Apple guarantee about the Imports user interface.
public enum PNGUploadCopy {
    private static let signature = Data([137, 80, 78, 71, 13, 10, 26, 10])
    private static let keyword = Data("PictureBridge-Resource-ID\0".utf8)
    private static let crcTable: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 { crc = (crc & 1 == 1) ? (0xedb88320 ^ (crc >> 1)) : (crc >> 1) }
        return crc
    }
    private static func crc32(_ bytes: Data.SubSequence) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in bytes { crc = crcTable[Int((crc ^ UInt32(byte)) & 255)] ^ (crc >> 8) }
        return crc ^ 0xffffffff
    }
    private static func word(_ data: Data, _ offset: Int) -> UInt32 {
        data[offset..<offset+4].reduce(0) { ($0 << 8) | UInt32($1) }
    }
    private static func appendWord(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) })
    }
    public static func resourceID(record: ImportRecord, albumID: String) -> String {
        // Length-delimited encoding; stable across retries, distinct per receipt
        // and per Mac's album. No local pathname or computer name is disclosed.
        let fields = ["PictureBridge-PNG-v1", albumID, String(record.id), record.digest]
        let bytes = fields.reduce(into: Data()) { data, field in
            let value = Data(field.utf8)
            appendWord(UInt32(value.count), to: &data); data.append(value)
        }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    @discardableResult
    public static func prepare(_ image: PreparedImage, albumID: String) throws -> Bool {
        let original = URL(fileURLWithPath: image.record.path).resolvingSymlinksInPath().standardizedFileURL
        guard image.url.resolvingSymlinksInPath().standardizedFileURL != original else {
            throw BridgeError("上传副本不能指向本地原图")
        }
        let handle = try FileHandle(forReadingFrom: image.url)
        defer { try? handle.close() }
        guard try handle.read(upToCount: 8) == signature else { return false }
        let input = try Data(contentsOf: image.url, options: .mappedIfSafe)
        let output = try addingIdentity(to: input, id: resourceID(record: image.record, albumID: albumID))
        if output != input { try output.write(to: image.url, options: .atomic) }
        return true
    }
    /// Preserves every existing chunk byte-for-byte, including color, alpha,
    /// EXIF, animation and compressed image data. Only appends a standard tEXt.
    public static func addingIdentity(to input: Data, id: String) throws -> Data {
        guard input.starts(with: signature) else { return input }
        guard !id.isEmpty, id.utf8.count <= 128, id.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw BridgeError("上传副本的识别信息无效")
        }
        let payload = keyword + Data(id.utf8)
        var offset = 8, imageDataSeen = false, identitySeen = false
        while offset <= input.count - 12 {
            let length = Int(word(input, offset))
            guard length <= 0x7fffffff, length <= input.count - offset - 12 else { break }
            let end = offset + length + 12
            let type = String(decoding: input[offset+4..<offset+8], as: UTF8.self)
            guard crc32(input[offset+4..<end-4]) == word(input, end-4),
                  offset != 8 || (type == "IHDR" && length == 13) else { break }
            if type == "IDAT" { imageDataSeen = true }
            if type == "tEXt", input[offset+8..<end-4] == payload { identitySeen = true }
            if type == "IEND" {
                guard length == 0, end == input.count, imageDataSeen else { break }
                if identitySeen { return input }
                var chunk = Data()
                appendWord(UInt32(payload.count), to: &chunk)
                chunk.append(Data("tEXt".utf8)); chunk.append(payload)
                appendWord(crc32(chunk[4...]), to: &chunk)
                var output = Data(input[..<offset]); output.append(chunk); output.append(input[offset...])
                return output
            }
            offset = end
        }
        throw BridgeError("PNG 文件结构或校验不完整，未修改原图；请检查该图片后重试")
    }
}
