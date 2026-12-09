import SwiftUI
import APKParsing

struct InspectorScreen: View {
    @EnvironmentObject private var store: LibraryStore
    let id: UUID

    var body: some View {
        Group {
            if let inspection = store.inspection(for: id) {
                InspectorContent(inspection: inspection)
            } else if store.isParsing {
                ProgressView("正在解析")
                    .tint(AnalyzerTheme.accent)
                    .foregroundStyle(AnalyzerTheme.text)
            } else {
                Text("还没有解析结果")
                    .foregroundStyle(AnalyzerTheme.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AnalyzerTheme.background)
        .navigationTitle("检查结果")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.open(id) }
    }
}

private struct InspectorContent: View {
    let inspection: Inspection

    var body: some View {
        if inspection.kind == .ipa {
            IPAInspectorContent(inspection: inspection)
        } else {
            apkContent
        }
    }

    private var apkContent: some View {
        List {
            Section("应用信息") {
                row("包名", inspection.manifest?.package ?? "未知")
                row("版本", versionText)
                row("最低 SDK", inspection.manifest?.minSdk ?? "未知")
                row("目标 SDK", inspection.manifest?.targetSdk ?? "未知")
            }
            Section("权限（\(inspection.manifest?.permissions.count ?? 0)）") {
                if let permissions = inspection.manifest?.permissions, !permissions.isEmpty {
                    ForEach(permissions) { permission in
                        Text(permission.name)
                            .font(AnalyzerTheme.monoSmall)
                    }
                } else {
                    Text("没有声明权限").foregroundStyle(AnalyzerTheme.muted)
                }
            }
            Section("组件") {
                componentRows("Activity", inspection.manifest?.activities ?? [])
                componentRows("Service", inspection.manifest?.services ?? [])
                componentRows("Receiver", inspection.manifest?.receivers ?? [])
                componentRows("Provider", inspection.manifest?.providers ?? [])
            }
            Section("文件（\(inspection.entries.count)）") {
                ForEach(inspection.entries) { entry in
                    Text(entry.path)
                        .font(AnalyzerTheme.monoSmall)
                }
            }
            Section("AndroidManifest.xml") {
                Text(inspection.manifestXML ?? inspection.manifestError ?? "没有可读的清单")
                    .font(AnalyzerTheme.monoSmall)
                    .textSelection(.enabled)
            }
        }
        .scrollContentBackground(.hidden)
        .background(AnalyzerTheme.background)
    }

    private var versionText: String {
        let name = inspection.manifest?.versionName ?? ""
        let code = inspection.manifest?.versionCode ?? ""
        if name.isEmpty && code.isEmpty { return "未知" }
        if code.isEmpty { return name }
        if name.isEmpty { return code }
        return "\(name) (\(code))"
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(AnalyzerTheme.muted)
            Text(value)
                .font(AnalyzerTheme.monoSmall)
                .foregroundStyle(AnalyzerTheme.text)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func componentRows(_ title: String, _ items: [ComponentInfo]) -> some View {
        if items.isEmpty {
            Text("\(title)：无")
                .foregroundStyle(AnalyzerTheme.muted)
        } else {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(AnalyzerTheme.muted)
                    Text(item.name)
                        .font(AnalyzerTheme.monoSmall)
                }
            }
        }
    }
}

private struct IPAInspectorContent: View {
    let inspection: Inspection

    private var ipa: IPAInfo? { inspection.ipa }

    var body: some View {
        List {
            Section("应用信息") {
                row("类型", "IPA")
                row("应用名称", ipa?.preferredName ?? "未知")
                row("Bundle ID", ipa?.bundleIdentifier ?? "未知")
                row("版本", versionText)
                row("最低系统版本", ipa?.minimumOSVersion ?? "未知")
                row("设备类型", listText(ipa?.deviceFamilies))
                row("应用包路径", ipa?.appBundlePath ?? "未知")
                if let format = ipa?.infoPlistFormat {
                    row("Info.plist 格式", format.rawValue)
                }
                if let error = ipa?.infoPlistError {
                    Text(error)
                        .font(AnalyzerTheme.monoSmall)
                        .foregroundStyle(AnalyzerTheme.warning)
                }
            }
            Section("隐私权限说明（\(ipa?.privacyUsageDescriptions.count ?? 0)）") {
                if let usages = ipa?.privacyUsageDescriptions, !usages.isEmpty {
                    ForEach(usages) { usage in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(usage.key)
                                .font(AnalyzerTheme.monoSmall)
                                .foregroundStyle(AnalyzerTheme.muted)
                            Text(usage.text.isEmpty ? "（空）" : usage.text)
                                .font(.body)
                                .foregroundStyle(AnalyzerTheme.text)
                                .textSelection(.enabled)
                        }
                    }
                } else {
                    Text("没有隐私权限说明").foregroundStyle(AnalyzerTheme.muted)
                }
            }
            Section("URL Schemes（\(ipa?.urlSchemes.count ?? 0)）") {
                if let schemes = ipa?.urlSchemes, !schemes.isEmpty {
                    ForEach(schemes, id: \.self) { scheme in
                        Text(scheme + "://")
                            .font(AnalyzerTheme.monoSmall)
                    }
                } else {
                    Text("没有注册 URL Scheme").foregroundStyle(AnalyzerTheme.muted)
                }
            }
            Section("内嵌 Frameworks（\(ipa?.frameworks.count ?? 0)）") {
                bundleRows(ipa?.frameworks ?? [], empty: "没有内嵌 Framework")
            }
            Section("App 扩展（\(ipa?.appExtensions.count ?? 0)）") {
                bundleRows(ipa?.appExtensions ?? [], empty: "没有 App 扩展")
            }
            if !inspection.warnings.isEmpty {
                Section("提示") {
                    ForEach(inspection.warnings, id: \.self) { warning in
                        Text(warning)
                            .font(.footnote)
                            .foregroundStyle(AnalyzerTheme.warning)
                    }
                }
            }
            Section("文件树（\(inspection.entries.count)）") {
                ForEach(flattenedTree, id: \.path) { item in
                    HStack(spacing: 6) {
                        Image(systemName: item.node.isDirectory ? "folder" : "doc")
                            .font(.caption)
                            .foregroundStyle(item.node.isDirectory ? AnalyzerTheme.accent : AnalyzerTheme.muted)
                            .accessibilityHidden(true)
                        Text(item.node.name + (item.node.isDirectory ? "/" : ""))
                            .font(AnalyzerTheme.monoSmall)
                    }
                    .padding(.leading, CGFloat(item.depth) * 14)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AnalyzerTheme.background)
    }

    private var versionText: String {
        let short = ipa?.shortVersion ?? ""
        let build = ipa?.buildNumber ?? ""
        if short.isEmpty && build.isEmpty { return "未知" }
        if build.isEmpty { return short }
        if short.isEmpty { return "Build \(build)" }
        return "\(short) (Build \(build))"
    }

    private var flattenedTree: [TreeRow] {
        var rows: [TreeRow] = []
        func walk(_ nodes: [FileNode], depth: Int) {
            for node in nodes {
                rows.append(TreeRow(node: node, depth: depth))
                if let children = node.children {
                    walk(children, depth: depth + 1)
                }
            }
        }
        walk(inspection.fileTree, depth: 0)
        return rows
    }

    private struct TreeRow {
        let node: FileNode
        let depth: Int
        var path: String { node.id }
    }

    private func listText(_ values: [String]?) -> String {
        guard let values, !values.isEmpty else { return "未声明" }
        return values.joined(separator: "、")
    }

    @ViewBuilder
    private func bundleRows(_ items: [IPAEmbeddedBundle], empty: String) -> some View {
        if items.isEmpty {
            Text(empty).foregroundStyle(AnalyzerTheme.muted)
        } else {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(AnalyzerTheme.monoSmall)
                        .foregroundStyle(AnalyzerTheme.text)
                    if let identifier = item.bundleIdentifier {
                        Text(identifier)
                            .font(.caption)
                            .foregroundStyle(AnalyzerTheme.muted)
                    }
                }
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(AnalyzerTheme.muted)
            Text(value)
                .font(AnalyzerTheme.monoSmall)
                .foregroundStyle(AnalyzerTheme.text)
                .textSelection(.enabled)
        }
    }
}
