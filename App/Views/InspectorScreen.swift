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
