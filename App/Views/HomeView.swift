import SwiftUI

struct RootView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var showImporter = false

    private var apkTypes: [UTType] {
        var types: [UTType] = []
        if let declared = UTType("com.android.package-archive") {
            types.append(declared)
        }
        if let apk = UTType(filenameExtension: "apk") {
            types.append(apk)
        }
        if let ipa = UTType(filenameExtension: "ipa") {
            types.append(ipa)
        }
        types.append(contentsOf: [.zip, .archive, .data])
        return types
    }

    var body: some View {
        NavigationStack(path: $store.path) {
            HomeView(showImporter: $showImporter)
                .navigationDestination(for: UUID.self) { id in
                    InspectorScreen(id: id)
                }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: apkTypes, allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { store.importFile(url) }
            case .failure(let error):
                store.errorMessage = error.localizedDescription
            }
        }
        .alert("无法导入", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var store: LibraryStore
    @Binding var showImporter: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                importButton
                if store.items.isEmpty {
                    emptyState
                } else {
                    recentList
                }
                footnote
            }
            .padding(20)
        }
        .background(AnalyzerTheme.background)
        .navigationTitle("APK Analyzer")
        .navigationBarTitleDisplayMode(.inline)
        .overlay { importingOverlay }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Chip(title: "本机解析 · 不上传", systemImage: "lock.iphone", filled: true)
            Text("查看 APK 的清单、权限、组件、原生库和资源，或 IPA 的 Info.plist、隐私说明、URL Schemes、Framework 和扩展。")
                .font(.title2.weight(.semibold))
                .foregroundStyle(AnalyzerTheme.text)
                .fixedSize(horizontal: false, vertical: true)
            Text("文件只在这台 iPhone 上读取。这个工具不会安装 APK 或 IPA，也不会修改它们的签名。")
                .font(.body)
                .foregroundStyle(AnalyzerTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var importButton: some View {
        Button {
            showImporter = true
        } label: {
            Label("选择 APK 或 IPA", systemImage: "folder.badge.plus")
                .font(.headline)
                .foregroundStyle(AnalyzerTheme.accentInk)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 52)
                .background(AnalyzerTheme.accent)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .accessibilityHint("从文件 App 选择一个 APK 或 IPA")
    }

    private var emptyState: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "archivebox")
                    .font(.title2)
                    .foregroundStyle(AnalyzerTheme.accent)
                    .accessibilityHidden(true)
                Text("还没有 APK 或 IPA")
                    .font(.headline)
                    .foregroundStyle(AnalyzerTheme.text)
                Text("用上面的按钮选择文件，或在系统分享菜单里用 APK Analyzer 打开。")
                    .font(.subheadline)
                    .foregroundStyle(AnalyzerTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var recentList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("最近打开")
                .font(.headline)
                .foregroundStyle(AnalyzerTheme.text)
            ForEach(store.items) { item in
                NavigationLink(value: item.id) {
                    recentRow(item)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        store.delete(item)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
                .swipeActions {
                    Button(role: .destructive) {
                        store.delete(item)
                    } label: {
                        Text("删除")
                    }
                }
            }
        }
    }

    private func recentRow(_ item: StoredAPK) -> some View {
        HStack(spacing: 12) {
            Text(item.resolvedKind.label)
                .font(.caption.weight(.bold))
                .foregroundStyle(AnalyzerTheme.accent)
                .frame(width: 44, height: 44)
                .background(AnalyzerTheme.surface2)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.packageName ?? item.fileName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AnalyzerTheme.text)
                    .lineLimit(1)
                Text(subtitle(item))
                    .font(.caption)
                    .foregroundStyle(AnalyzerTheme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(AnalyzerTheme.muted)
                .accessibilityHidden(true)
        }
        .padding(12)
        .background(AnalyzerTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.packageName ?? item.fileName)
        .accessibilityHint("打开检查结果")
    }

    private func subtitle(_ item: StoredAPK) -> String {
        var parts: [String] = [item.fileName]
        if let version = item.versionName, !version.isEmpty {
            parts.append("v\(version)")
        }
        parts.append(item.importedAt.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " · ")
    }

    private var footnote: some View {
        Text("也可以把 APK 或 IPA 交给系统分享菜单。文档类型已注册；分享扩展需要 App Group 才能把文件交给主应用。")
            .font(.footnote)
            .foregroundStyle(AnalyzerTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var importingOverlay: some View {
        if store.isImporting {
            ZStack {
                Color.black.opacity(0.45).ignoresSafeArea()
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(AnalyzerTheme.accent)
                    Text("正在读取并解析")
                        .font(.headline)
                        .foregroundStyle(AnalyzerTheme.text)
                }
                .padding(24)
                .background(AnalyzerTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("正在读取并解析")
        }
    }
}

import UniformTypeIdentifiers
