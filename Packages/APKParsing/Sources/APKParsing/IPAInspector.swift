import Foundation

/// Which kind of package an archive is, decided from its contents.
public enum PackageKind: String, Codable, Hashable, Sendable {
    case apk
    case ipa

    public var label: String {
        switch self {
        case .apk: return "APK"
        case .ipa: return "IPA"
        }
    }
}

public struct IPAUsageDescription: Identifiable, Equatable, Hashable, Sendable {
    public let key: String
    public let text: String
    public var id: String { key }
}

public struct IPAEmbeddedBundle: Identifiable, Equatable, Hashable, Sendable {
    public let name: String
    public let path: String
    public let bundleIdentifier: String?
    public let version: String?
    public var id: String { path }
}

/// Information read from `Payload/<Name>.app/Info.plist` and the app bundle layout.
public struct IPAInfo: Equatable, Sendable {
    public var appBundlePath: String
    public var displayName: String?
    public var bundleName: String?
    public var bundleIdentifier: String?
    public var shortVersion: String?
    public var buildNumber: String?
    public var minimumOSVersion: String?
    public var executable: String?
    public var deviceFamilies: [String]
    public var privacyUsageDescriptions: [IPAUsageDescription]
    public var urlSchemes: [String]
    public var frameworks: [IPAEmbeddedBundle]
    public var appExtensions: [IPAEmbeddedBundle]
    public var infoPlistPath: String?
    public var infoPlistFormat: PlistFormat?
    public var infoPlistError: String?

    /// CFBundleDisplayName, falling back to CFBundleName.
    public var preferredName: String? {
        if let displayName, !displayName.isEmpty { return displayName }
        if let bundleName, !bundleName.isEmpty { return bundleName }
        return nil
    }
}

public enum PackageDetector {
    /// IPA if the archive has `Payload/<Name>.app/`; otherwise APK if `AndroidManifest.xml`
    /// sits at the archive root; otherwise nil.
    public static func detect(entries: [ZipEntry]) -> PackageKind? {
        if !ipaAppRoots(entries: entries).isEmpty { return .ipa }
        if entries.contains(where: { $0.path == "AndroidManifest.xml" }) { return .apk }
        return nil
    }

    /// Paths such as `Payload/Demo.app`, sorted.
    public static func ipaAppRoots(entries: [ZipEntry]) -> [String] {
        var roots = Set<String>()
        for entry in entries {
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2 else { continue }
            guard parts[0].caseInsensitiveCompare("Payload") == .orderedSame else { continue }
            let bundle = parts[1]
            guard bundle.count > 4, bundle.lowercased().hasSuffix(".app") else { continue }
            roots.insert(parts[0] + "/" + bundle)
        }
        return roots.sorted()
    }
}

/// Entry point that picks the APK or IPA reader based on archive contents.
public enum PackageInspector {
    public static func inspect(url: URL) throws -> Inspection {
        let archive = try ZipArchive(url: url)
        return try inspect(archive: archive, displayName: url.lastPathComponent)
    }

    public static func inspect(data: Data, displayName: String) throws -> Inspection {
        let archive = try ZipArchive(data: data)
        return try inspect(archive: archive, displayName: displayName)
    }

    static func inspect(archive: ZipArchive, displayName: String) throws -> Inspection {
        if PackageDetector.detect(entries: archive.entries) == .ipa {
            return IPAInspector.inspect(archive: archive, displayName: displayName)
        }
        return try APKInspector.inspect(archive: archive, displayName: displayName)
    }
}

enum IPAInspector {
    static func inspect(archive: ZipArchive, displayName: String) -> Inspection {
        var warnings: [String] = []
        for entry in archive.entries where entry.isEncrypted {
            warnings.append("已跳过加密条目 \(entry.path)。本工具不会解密。")
        }

        let roots = PackageDetector.ipaAppRoots(entries: archive.entries)
        let appRoot = roots.first ?? "Payload"
        if roots.count > 1 {
            warnings.append("IPA 里有多个 .app，只分析 \(appRoot)。")
        }

        var info = IPAInfo(
            appBundlePath: appRoot,
            displayName: nil,
            bundleName: nil,
            bundleIdentifier: nil,
            shortVersion: nil,
            buildNumber: nil,
            minimumOSVersion: nil,
            executable: nil,
            deviceFamilies: [],
            privacyUsageDescriptions: [],
            urlSchemes: [],
            frameworks: [],
            appExtensions: [],
            infoPlistPath: nil,
            infoPlistFormat: nil,
            infoPlistError: nil
        )

        let plistPath = appRoot + "/Info.plist"
        if let entry = archive.entry(at: plistPath) {
            info.infoPlistPath = plistPath
            do {
                let extracted = try archive.extract(entry)
                if !extracted.crcMatches {
                    warnings.append("Info.plist 的 CRC 与中央目录不一致，仍继续解析。")
                }
                let parsed = try PropertyListReader.parse(extracted.data)
                info.infoPlistFormat = parsed.format
                if let dictionary = parsed.value.dictionaryValue {
                    fill(&info, from: dictionary)
                } else {
                    info.infoPlistError = "Info.plist 的根不是字典"
                }
            } catch {
                info.infoPlistError = String(describing: error)
            }
        } else {
            info.infoPlistError = "IPA 里没有 \(plistPath)"
        }

        info.frameworks = embeddedBundles(archive, appRoot: appRoot, folder: "Frameworks", suffix: ".framework")
        info.appExtensions = embeddedBundles(archive, appRoot: appRoot, folder: "PlugIns", suffix: ".appex")

        return Inspection(
            displayName: displayName,
            archive: archive,
            entries: archive.entries,
            fileTree: makeTree(archive.entries),
            manifest: nil,
            manifestXML: nil,
            manifestError: nil,
            strings: [],
            resourceError: nil,
            nativeLibraries: [],
            layoutPaths: [],
            warnings: warnings,
            iconPath: nil,
            resources: nil,
            kind: .ipa,
            ipa: info
        )
    }

    private static func fill(_ info: inout IPAInfo, from dictionary: [String: PlistValue]) {
        info.displayName = nonEmpty(dictionary["CFBundleDisplayName"]?.stringValue)
        info.bundleName = nonEmpty(dictionary["CFBundleName"]?.stringValue)
        info.bundleIdentifier = nonEmpty(dictionary["CFBundleIdentifier"]?.stringValue)
        info.shortVersion = nonEmpty(dictionary["CFBundleShortVersionString"]?.stringValue)
        info.buildNumber = nonEmpty(dictionary["CFBundleVersion"]?.stringValue)
        info.minimumOSVersion = nonEmpty(dictionary["MinimumOSVersion"]?.stringValue)
        info.executable = nonEmpty(dictionary["CFBundleExecutable"]?.stringValue)

        if let families = dictionary["UIDeviceFamily"] {
            let values: [PlistValue]
            if let array = families.arrayValue {
                values = array
            } else {
                values = [families]
            }
            info.deviceFamilies = values.compactMap { $0.integerValue }.map(deviceFamilyName)
        }

        info.privacyUsageDescriptions = dictionary.keys
            .filter { $0.hasPrefix("NS") && $0.hasSuffix("UsageDescription") }
            .sorted()
            .map { key in
                IPAUsageDescription(key: key, text: dictionary[key]?.stringValue ?? "")
            }

        var schemes: [String] = []
        if let urlTypes = dictionary["CFBundleURLTypes"]?.arrayValue {
            for urlType in urlTypes {
                guard let list = urlType.dictionaryValue?["CFBundleURLSchemes"]?.arrayValue else { continue }
                for scheme in list {
                    if let text = scheme.stringValue, !text.isEmpty, !schemes.contains(text) {
                        schemes.append(text)
                    }
                }
            }
        }
        info.urlSchemes = schemes
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    static func deviceFamilyName(_ value: Int64) -> String {
        switch value {
        case 1: return "iPhone / iPod touch (1)"
        case 2: return "iPad (2)"
        case 3: return "Apple TV (3)"
        case 4: return "Apple Watch (4)"
        case 6: return "Mac (6)"
        case 7: return "Apple Vision (7)"
        default: return "未知 (\(value))"
        }
    }

    private static func embeddedBundles(
        _ archive: ZipArchive,
        appRoot: String,
        folder: String,
        suffix: String
    ) -> [IPAEmbeddedBundle] {
        let prefix = appRoot + "/" + folder + "/"
        var names: [String] = []
        for entry in archive.entries where entry.path.hasPrefix(prefix) {
            let rest = entry.path.dropFirst(prefix.count)
            guard let first = rest.split(separator: "/", omittingEmptySubsequences: true).first else { continue }
            let name = String(first)
            guard name.count > suffix.count, name.lowercased().hasSuffix(suffix) else { continue }
            if !names.contains(name) { names.append(name) }
        }
        return names.sorted { $0.lowercased() < $1.lowercased() }.map { name in
            let path = prefix + name
            var identifier: String?
            var version: String?
            if let entry = archive.entry(at: path + "/Info.plist"),
               let extracted = try? archive.extract(entry),
               let parsed = try? PropertyListReader.parse(extracted.data),
               let dictionary = parsed.value.dictionaryValue {
                identifier = nonEmpty(dictionary["CFBundleIdentifier"]?.stringValue)
                version = nonEmpty(dictionary["CFBundleShortVersionString"]?.stringValue)
            }
            return IPAEmbeddedBundle(name: name, path: path, bundleIdentifier: identifier, version: version)
        }
    }
}
