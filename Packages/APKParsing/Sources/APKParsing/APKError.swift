import Foundation

public enum APKError: Error, CustomStringConvertible, Sendable {
    case notAZip
    case truncated
    case badZip(String)
    case encrypted(String)
    case unsupportedCompression(UInt16, String)
    case tooLarge(String)
    case inflateFailed(String)
    case badXML(String)
    case badResourceTable(String)
    case badPlist(String)

    public var description: String {
        switch self {
        case .notAZip:
            return "这不是 ZIP / APK / IPA 文件"
        case .truncated:
            return "文件在解析过程中被截断"
        case .badZip(let message):
            return message
        case .encrypted(let path):
            return "条目已加密，检查工具不会尝试解密：\(path)"
        case .unsupportedCompression(let method, let path):
            return "不支持的压缩方式 \(method)：\(path)"
        case .tooLarge(let path):
            return "条目超过大小上限：\(path)"
        case .inflateFailed(let message):
            return "Deflate 解压失败：\(message)"
        case .badXML(let message):
            return "二进制 XML 无法解析：\(message)"
        case .badResourceTable(let message):
            return "resources.arsc 无法解析：\(message)"
        case .badPlist(let message):
            return "plist 无法解析：\(message)"
        }
    }
}
