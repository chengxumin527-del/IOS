import Foundation
import APKParsing

struct StoredAPK: Codable, Identifiable, Hashable {
    var id: UUID
    var fileName: String
    var packageName: String?
    var versionName: String?
    var importedAt: Date
    /// APK or IPA. Missing in libraries saved before IPA support; those are APKs.
    var kind: PackageKind?

    var resolvedKind: PackageKind { kind ?? .apk }
}

private struct PendingImport: Codable {
    var relativePath: String
    var fileName: String
}

enum AppGroup {
    static let identifier = "group.com.apkanalyzer.shared"
    static let urlScheme = "apkanalyzer"
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published var items: [StoredAPK] = []
    @Published var path: [UUID] = []
    @Published var isImporting = false
    @Published var isParsing = false
    @Published var errorMessage: String?

    private var cache: [UUID: Inspection] = [:]
    private let directory: URL
    private let indexURL: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("APKAnalyzer", isDirectory: true)
        directory = base.appendingPathComponent("files", isDirectory: true)
        indexURL = base.appendingPathComponent("library.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    func inspection(for id: UUID) -> Inspection? {
        cache[id]
    }

    func open(_ id: UUID) {
        guard cache[id] == nil, let item = items.first(where: { $0.id == id }) else { return }
        isParsing = true
        let url = fileURL(id)
        Task.detached {
            do {
                let inspection = try PackageInspector.inspect(url: url)
                await self.storeParsed(id, inspection)
            } catch {
                await self.fail(error.localizedDescription)
            }
        }
    }

    func importFile(_ url: URL) {
        isImporting = true
        errorMessage = nil
        let accessing = url.startAccessingSecurityScopedResource()
        let sourceName = url.lastPathComponent.isEmpty ? "imported.apk" : url.lastPathComponent
        Task.detached {
            defer {
                if accessing { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                let inspection = try PackageInspector.inspect(data: data, displayName: sourceName)
                let id = UUID()
                let destination = await self.fileURL(id)
                try data.write(to: destination, options: .atomic)
                let item = StoredAPK(
                    id: id,
                    fileName: sourceName,
                    packageName: LibrarySummary.identifier(of: inspection),
                    versionName: LibrarySummary.version(of: inspection),
                    importedAt: Date(),
                    kind: inspection.kind
                )
                await self.completeImport(item, inspection)
            } catch {
                await self.fail(String(describing: error))
            }
        }
    }

    func handleOpenURL(_ url: URL) {
        if url.scheme == AppGroup.urlScheme {
            consumeSharedInbox()
            return
        }
        if url.isFileURL {
            importFile(url)
        }
    }

    func consumeSharedInbox() {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier) else {
            return
        }
        let pending = container.appendingPathComponent("pending-import.json")
        guard let data = try? Data(contentsOf: pending),
              let info = try? JSONDecoder().decode(PendingImport.self, from: data) else {
            return
        }
        try? FileManager.default.removeItem(at: pending)
        let file = container.appendingPathComponent(info.relativePath)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        importFile(file)
    }

    func delete(_ item: StoredAPK) {
        items.removeAll { $0.id == item.id }
        cache[item.id] = nil
        try? FileManager.default.removeItem(at: fileURL(item.id))
        if path.last == item.id { path.removeAll() }
        persist()
    }

    func fileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("apk")
    }

    private func completeImport(_ item: StoredAPK, _ inspection: Inspection) {
        items.insert(item, at: 0)
        cache[item.id] = inspection
        persist()
        path = [item.id]
        isImporting = false
        isParsing = false
    }

    private func storeParsed(_ id: UUID, _ inspection: Inspection) {
        cache[id] = inspection
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].packageName = LibrarySummary.identifier(of: inspection)
            items[index].versionName = LibrarySummary.version(of: inspection)
            items[index].kind = inspection.kind
            persist()
        }
        isParsing = false
    }

    private func fail(_ message: String) {
        errorMessage = message
        isImporting = false
        isParsing = false
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([StoredAPK].self, from: data) else { return }
        items = decoded.sorted { $0.importedAt > $1.importedAt }
    }

    private func persist() {
        let folder = indexURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }
}

enum LibrarySummary {
    static func identifier(of inspection: Inspection) -> String? {
        switch inspection.kind {
        case .ipa:
            return inspection.ipa?.bundleIdentifier ?? inspection.ipa?.preferredName
        case .apk:
            return inspection.manifest?.package
        }
    }

    static func version(of inspection: Inspection) -> String? {
        switch inspection.kind {
        case .ipa:
            return inspection.ipa?.shortVersion
        case .apk:
            return inspection.manifest?.versionName
        }
    }

}
