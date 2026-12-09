import Foundation

public struct ManifestPermission: Identifiable, Equatable, Hashable, Sendable {
    public let name: String
    public let maxSdk: String?

    public var id: String { name + (maxSdk ?? "") }
}

public struct ComponentInfo: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let kind: String
    public let name: String
    public let exported: String?
    public let permission: String?
    public let authorities: String?
    public let target: String?
    public let actions: [String]
    public let categories: [String]
}

public struct ManifestSummary: Equatable, Sendable {
    public var package: String
    public var versionName: String?
    public var versionCode: String?
    public var minSdk: String?
    public var targetSdk: String?
    public var maxSdk: String?
    public var compileSdk: String?
    public var label: String?
    public var debuggable: Bool?
    public var allowBackup: Bool?
    public var permissions: [ManifestPermission]
    public var declaredPermissions: [String]
    public var activities: [ComponentInfo]
    public var services: [ComponentInfo]
    public var receivers: [ComponentInfo]
    public var providers: [ComponentInfo]
}

public struct NativeLibrary: Identifiable, Equatable, Hashable, Sendable {
    public let path: String
    public let abi: String
    public let name: String
    public let size: UInt64
    public let elfArch: String?

    public var id: String { path }
}

public struct FileNode: Identifiable, Hashable, Sendable {
    public let name: String
    public let path: String
    public let entry: ZipEntry?
    public let children: [FileNode]?

    public var id: String { path.isEmpty ? name : path }
    public var isDirectory: Bool { children != nil }
}

public struct LayoutAttribute: Identifiable, Equatable, Hashable, Sendable {
    public let name: String
    public let value: String
    public var id: String { name }
}

public struct LayoutNode: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let attributes: [LayoutAttribute]
    public let children: [LayoutNode]

    public func value(for key: String) -> String? {
        attributes.first { attribute in
            attribute.name == key || attribute.name.hasSuffix(":" + key)
        }?.value
    }
}

public final class Inspection: @unchecked Sendable {
    public let displayName: String
    public let entries: [ZipEntry]
    public let fileTree: [FileNode]
    public let manifest: ManifestSummary?
    public let manifestXML: String?
    public let manifestError: String?
    public let strings: [AppString]
    public let resourceError: String?
    public let nativeLibraries: [NativeLibrary]
    public let layoutPaths: [String]
    public let warnings: [String]
    public let iconPath: String?
    /// APK or IPA, decided from the archive contents.
    public let kind: PackageKind
    /// Present when `kind == .ipa`.
    public let ipa: IPAInfo?

    private let archive: ZipArchive
    private let resources: ResourceTable?

    public var stringLookup: [String: String] {
        var map: [String: String] = [:]
        for item in strings where map[item.name] == nil || item.locale.isEmpty {
            if item.locale.isEmpty || map[item.name] == nil {
                map[item.name] = item.value
            }
        }
        return map
    }

    public func data(at path: String) throws -> Data {
        let extracted = try archive.extract(path: path)
        return extracted.data
    }

    public func xmlText(at path: String) throws -> String {
        let extracted = try archive.extract(path: path)
        if !extracted.crcMatches {
            // Still show the XML. The warning list already covers manifest and resources.
        }
        if let document = try? AndroidBinaryXML.parse(data: extracted.data, resources: resources),
           document.root != nil {
            return document.prettyPrinted()
        }
        if let text = String(data: extracted.data, encoding: .utf8), text.contains("<") {
            return text
        }
        throw APKError.badXML("无法把 \(path) 显示成 XML")
    }

    public func layoutTree(at path: String) throws -> LayoutNode {
        let extracted = try archive.extract(path: path)
        let document = try AndroidBinaryXML.parse(data: extracted.data, resources: resources)
        guard let root = document.root else { throw APKError.badXML("布局没有根节点") }
        return layoutNode(from: root, index: "0")
    }

    init(
        displayName: String,
        archive: ZipArchive,
        entries: [ZipEntry],
        fileTree: [FileNode],
        manifest: ManifestSummary?,
        manifestXML: String?,
        manifestError: String?,
        strings: [AppString],
        resourceError: String?,
        nativeLibraries: [NativeLibrary],
        layoutPaths: [String],
        warnings: [String],
        iconPath: String?,
        resources: ResourceTable?,
        kind: PackageKind = .apk,
        ipa: IPAInfo? = nil
    ) {
        self.displayName = displayName
        self.archive = archive
        self.entries = entries
        self.fileTree = fileTree
        self.manifest = manifest
        self.manifestXML = manifestXML
        self.manifestError = manifestError
        self.strings = strings
        self.resourceError = resourceError
        self.nativeLibraries = nativeLibraries
        self.layoutPaths = layoutPaths
        self.warnings = warnings
        self.iconPath = iconPath
        self.resources = resources
        self.kind = kind
        self.ipa = ipa
    }
}

public enum APKInspector {
    public static func inspect(url: URL) throws -> Inspection {
        let archive = try ZipArchive(url: url)
        return try inspect(archive: archive, displayName: url.lastPathComponent)
    }

    public static func inspect(data: Data, displayName: String) throws -> Inspection {
        let archive = try ZipArchive(data: data)
        return try inspect(archive: archive, displayName: displayName)
    }

    static func inspect(archive: ZipArchive, displayName: String) throws -> Inspection {
        var warnings: [String] = []
        for entry in archive.entries where entry.isEncrypted {
            warnings.append("已跳过加密条目 \(entry.path)。本工具不会解密。")
        }

        var resources: ResourceTable?
        var resourceError: String?
        var strings: [AppString] = []
        if let arsc = archive.entry(at: "resources.arsc") {
            do {
                let extracted = try archive.extract(arsc)
                if !extracted.crcMatches {
                    warnings.append("resources.arsc 的 CRC 与中央目录不一致，仍继续解析。")
                }
                let table = try ResourceTable.parse(data: extracted.data)
                resources = table
                strings = table.strings
            } catch {
                resourceError = String(describing: error)
            }
        }

        var manifest: ManifestSummary?
        var manifestXML: String?
        var manifestError: String?
        var iconPath: String?
        if let manifestEntry = archive.entry(at: "AndroidManifest.xml") {
            do {
                let extracted = try archive.extract(manifestEntry)
                if !extracted.crcMatches {
                    warnings.append("AndroidManifest.xml 的 CRC 与中央目录不一致，仍继续解析。")
                }
                let document = try AndroidBinaryXML.parse(data: extracted.data, resources: resources)
                manifestXML = document.prettyPrinted()
                if let root = document.root {
                    let summary = summarize(root: root, resources: resources)
                    manifest = summary.manifest
                    iconPath = summary.iconPath
                } else {
                    manifestError = "AndroidManifest.xml 没有根元素"
                }
            } catch {
                manifestError = String(describing: error)
            }
        } else {
            manifestError = "APK 里没有 AndroidManifest.xml"
        }

        if strings.isEmpty {
            strings = fallbackStrings(archive: archive, resources: resources)
        }

        let libraries = nativeLibraries(archive)
        let layouts = archive.entries.map(\.path).filter(isLayoutPath).sorted()
        return Inspection(
            displayName: displayName,
            archive: archive,
            entries: archive.entries,
            fileTree: makeTree(archive.entries),
            manifest: manifest,
            manifestXML: manifestXML,
            manifestError: manifestError,
            strings: strings,
            resourceError: resourceError,
            nativeLibraries: libraries,
            layoutPaths: layouts,
            warnings: warnings,
            iconPath: iconPath,
            resources: resources
        )
    }
}

private struct ManifestBuild {
    var manifest: ManifestSummary
    var iconPath: String?
}

private func summarize(root: XMLElement, resources: ResourceTable?) -> ManifestBuild {
    let package = root.attribute("package")?.value ?? ""
    let usesSDK = root.children.compactMap(asElement).first { $0.name == "uses-sdk" }
    let application = root.children.compactMap(asElement).first { $0.name == "application" }
    var permissions: [ManifestPermission] = []
    var declared: [String] = []
    for child in root.children.compactMap(asElement) {
        if child.name == "uses-permission" || child.name == "uses-permission-sdk-23" {
            if let name = child.attribute("name")?.value, !name.isEmpty {
                permissions.append(ManifestPermission(name: name, maxSdk: child.attribute("maxSdkVersion")?.value))
            }
        } else if child.name == "permission" {
            if let name = child.attribute("name")?.value, !name.isEmpty {
                declared.append(name)
            }
        }
    }

    var activities: [ComponentInfo] = []
    var services: [ComponentInfo] = []
    var receivers: [ComponentInfo] = []
    var providers: [ComponentInfo] = []
    var iconPath: String?
    var label: String?
    var debuggable: Bool?
    var allowBackup: Bool?
    if let application {
        label = resolvedText(application.attribute("label"), resources: resources)
        if let icon = application.attribute("icon"), let id = icon.resourceID {
            iconPath = resources?.bestFile(resourceID: id)
        }
        if let value = application.attribute("debuggable")?.value {
            debuggable = value == "true"
        }
        if let value = application.attribute("allowBackup")?.value {
            allowBackup = value == "true"
        }
        var componentIndex = 0
        for child in application.children.compactMap(asElement) {
            let kind: String
            switch child.name {
            case "activity", "activity-alias": kind = child.name
            case "service": kind = "service"
            case "receiver": kind = "receiver"
            case "provider": kind = "provider"
            default: continue
            }
            componentIndex += 1
            let info = componentInfo(child, kind: kind, index: componentIndex, package: package)
            switch kind {
            case "activity", "activity-alias": activities.append(info)
            case "service": services.append(info)
            case "receiver": receivers.append(info)
            default: providers.append(info)
            }
        }
    }

    let summary = ManifestSummary(
        package: package,
        versionName: root.attribute("versionName")?.value,
        versionCode: root.attribute("versionCode")?.value,
        minSdk: usesSDK?.attribute("minSdkVersion")?.value,
        targetSdk: usesSDK?.attribute("targetSdkVersion")?.value,
        maxSdk: usesSDK?.attribute("maxSdkVersion")?.value,
        compileSdk: root.attribute("compileSdkVersion")?.value,
        label: label,
        debuggable: debuggable,
        allowBackup: allowBackup,
        permissions: permissions,
        declaredPermissions: declared,
        activities: activities,
        services: services,
        receivers: receivers,
        providers: providers
    )
    return ManifestBuild(manifest: summary, iconPath: iconPath)
}

private func componentInfo(_ element: XMLElement, kind: String, index: Int, package: String) -> ComponentInfo {
    let rawName = element.attribute("name")?.value ?? ""
    var actions: [String] = []
    var categories: [String] = []
    for child in element.children.compactMap(asElement) where child.name == "intent-filter" {
        for filterChild in child.children.compactMap(asElement) {
            guard let name = filterChild.attribute("name")?.value else { continue }
            if filterChild.name == "action" { actions.append(name) }
            if filterChild.name == "category" { categories.append(name) }
        }
    }
    return ComponentInfo(
        id: "\(kind)-\(index)-\(rawName)",
        kind: kind,
        name: qualify(rawName, package: package),
        exported: element.attribute("exported")?.value,
        permission: element.attribute("permission")?.value,
        authorities: element.attribute("authorities")?.value,
        target: element.attribute("targetActivity").map { qualify($0.value, package: package) },
        actions: actions,
        categories: categories
    )
}

private func qualify(_ name: String, package: String) -> String {
    if name.isEmpty || package.isEmpty { return name }
    if name.hasPrefix(".") { return package + name }
    if !name.contains(".") { return package + "." + name }
    return name
}

private func resolvedText(_ attribute: XMLAttribute?, resources: ResourceTable?) -> String? {
    guard let attribute else { return nil }
    if let id = attribute.resourceID, let value = resources?.stringValue(resourceID: id), !value.isEmpty {
        return value
    }
    if attribute.value.hasPrefix("@string/") {
        let name = String(attribute.value.dropFirst("@string/".count))
        if let value = resources?.stringValue(named: name) { return value }
    }
    if attribute.value.hasPrefix("@") { return nil }
    return attribute.value.isEmpty ? nil : attribute.value
}

private func asElement(_ node: XMLNode) -> XMLElement? {
    if case .element(let element) = node { return element }
    return nil
}

private func isLayoutPath(_ path: String) -> Bool {
    guard path.hasSuffix(".xml") else { return false }
    let parts = path.split(separator: "/").map(String.init)
    guard parts.count >= 3, parts[0] == "res" else { return false }
    return parts[1].hasPrefix("layout")
}

private func fallbackStrings(archive: ZipArchive, resources: ResourceTable?) -> [AppString] {
    let paths = archive.entries.map(\.path).filter { path in
        let parts = path.split(separator: "/")
        guard parts.count >= 3, parts[0] == "res", parts[1].hasPrefix("values") else { return false }
        return path.hasSuffix("/strings.xml")
    }
    var collected: [AppString] = []
    for path in paths {
        guard let extracted = try? archive.extract(path: path),
              let document = try? AndroidBinaryXML.parse(data: extracted.data, resources: resources),
              let root = document.root else { continue }
        let locale = locale(fromValuesFolder: path)
        walkStrings(root, locale: locale, into: &collected)
    }
    return collected
}

private func locale(fromValuesFolder path: String) -> String {
    let parts = path.split(separator: "/").map(String.init)
    guard parts.count >= 2 else { return "" }
    let folder = parts[1]
    guard folder.hasPrefix("values-") else { return "" }
    return String(folder.dropFirst("values-".count))
}

private func walkStrings(_ element: XMLElement, locale: String, into list: inout [AppString]) {
    if element.name == "string", let name = element.attribute("name")?.value {
        let text = element.children.compactMap { node -> String? in
            if case .text(let value) = node { return value }
            return nil
        }.joined()
        if !name.isEmpty {
            list.append(AppString(name: name, value: text, locale: locale, resourceID: 0))
        }
    }
    for child in element.children.compactMap(asElement) {
        walkStrings(child, locale: locale, into: &list)
    }
}

private func nativeLibraries(_ archive: ZipArchive) -> [NativeLibrary] {
    archive.entries.compactMap { entry in
        guard entry.path.hasSuffix(".so") else { return nil }
        let parts = entry.path.split(separator: "/").map(String.init)
        var abi = "未知 ABI"
        if let index = parts.firstIndex(of: "lib"), index + 1 < parts.count - 1 {
            abi = parts[index + 1]
        } else if parts.count >= 2 {
            abi = parts[parts.count - 2]
        }
        let arch = elfArchitecture(archive, entry)
        return NativeLibrary(
            path: entry.path,
            abi: abi,
            name: parts.last ?? entry.path,
            size: entry.uncompressedSize,
            elfArch: arch
        )
    }
}

private func elfArchitecture(_ archive: ZipArchive, _ entry: ZipEntry) -> String? {
    guard let prefix = try? archive.prefix(entry, count: 20), prefix.count >= 20 else { return nil }
    guard prefix[0] == 0x7F, prefix[1] == 0x45, prefix[2] == 0x4C, prefix[3] == 0x46 else { return nil }
    let machine = UInt16(prefix[18]) | (UInt16(prefix[19]) << 8)
    switch machine {
    case 3: return "x86"
    case 40: return "ARM"
    case 62: return "x86_64"
    case 183: return "AArch64"
    default: return "ELF \(machine)"
    }
}

func makeTree(_ entries: [ZipEntry]) -> [FileNode] {
    final class Dir {
        var name: String
        var path: String
        var entry: ZipEntry?
        var children: [String: Dir] = [:]
        init(name: String, path: String) {
            self.name = name
            self.path = path
        }
    }

    let root = Dir(name: "", path: "")
    for entry in entries {
        let trimmed = entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
        let parts = trimmed.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { continue }
        var node = root
        var path = ""
        for (index, part) in parts.enumerated() {
            path = path.isEmpty ? part : path + "/" + part
            if node.children[part] == nil {
                node.children[part] = Dir(name: part, path: path)
            }
            node = node.children[part]!
            if index == parts.count - 1 {
                node.entry = entry
            }
        }
    }

    func freeze(_ dir: Dir) -> FileNode {
        let kids = dir.children.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        let childNodes = kids.map(freeze)
        let directory = dir.entry?.isDirectory == true || !childNodes.isEmpty || dir.entry == nil
        return FileNode(
            name: dir.name,
            path: dir.path,
            entry: dir.entry,
            children: directory ? childNodes : nil
        )
    }

    return root.children.values.sorted {
        $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
    }.map(freeze)
}

private func layoutNode(from element: XMLElement, index: String) -> LayoutNode {
    let attributes = element.attributes.map { attribute in
        let prefix: String
        if attribute.namespaceURI == AndroidValues.androidNamespace {
            prefix = "android:"
        } else {
            prefix = ""
        }
        return LayoutAttribute(name: prefix + attribute.name, value: attribute.value)
    }
    let children = element.children.compactMap(asElement).enumerated().map { offset, child in
        layoutNode(from: child, index: "\(index).\(offset)")
    }
    return LayoutNode(id: index, name: element.name, attributes: attributes, children: children)
}
